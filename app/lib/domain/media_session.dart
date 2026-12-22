import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'native_bridge.dart';

/// 语音媒体会话：flutter_webrtc + 被控端下发的 host TURN（relay-only）。
///
/// 结构：
///  - 主控不启动本地 TURN；`status` 里的 turnUrl/turnUsername/turnPassword 是
///    被控端 MediaGuard 预留的 host TURN 凭据，ICE 只允许 relay 中继；
///  - Dart 侧用 flutter_webrtc 建 PeerConnection；
///  - 信令（SDP / ICE candidate / media_ready / release）走 Direct v3 media ops：
///    reserve → offer → candidate* → media_ready → release；
///    host 只负责 answer，所以无论 asCaller 都由主控 createOffer，client 不发 answer_sdp；
///  - 音频只走 PCMU 8 kHz / 64 kbps / 20 ms，静音用 track.enabled 门控，挂断释放全部资源。
class TailPhoneMediaSession {
  TailPhoneMediaSession({required this.bridge, required this.log});

  final NativeBridge bridge;
  final void Function(String message)? log;

  /// Direct v3 的媒体 generation：每通电话的媒体会话固定从 1 开始。
  static const int _generation = 1;

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  String? _sessionId;
  bool _closed = false;
  bool _muted = false;
  bool _reserved = false;
  bool _offerSent = false;
  bool _readySent = false;
  bool _releaseSent = false;
  bool _remoteSdpSet = false;
  final List<Map<String, Object?>> _pendingCandidates = [];
  final List<_RemoteCandidate> _pendingRemoteCandidates = [];

  bool get active => _pc != null && !_closed;
  bool get muted => _muted;
  String? get sessionId => _sessionId;

  /// 用 host 下发的 TURN 凭据建立只走 relay 的 PeerConnection，并发起 offer。
  ///
  /// host 只 answer，所以无论 [asCaller] 为真还是假，offer 都由主控产生；
  /// 参数保留用于通话方向语义。没有可用的 host TURN 凭据时直接返回 false，
  /// 不会调用原生 mediaStart / 本地 TURN。建立失败时自行清理并返回 false。
  Future<bool> begin({
    required String sessionId,
    required Map<String, String>? ice,
    required bool asCaller,
  }) async {
    if (_closed || _pc != null) return false;
    _sessionId = sessionId;
    final url = (ice?['url'] ?? '').trim();
    final username = ice?['username'] ?? '';
    final password = ice?['password'] ?? '';
    if (url.isEmpty || username.isEmpty || password.isEmpty) {
      log?.call('media unavailable: host TURN credentials missing');
      return false;
    }
    try {
      final pc = await createPeerConnection(
        {
          'iceServers': [
            {'urls': url, 'username': username, 'credential': password},
          ],
          // 只使用 host TURN 中继：不暴露 host/srflx 候选，也不落到公网 ICE。
          'iceTransportPolicy': 'relay',
          'sdpSemantics': 'unified-plan',
          'bundlePolicy': 'max-bundle',
          'rtcpMuxPolicy': 'require',
        },
        {
          'mandatory': {},
          'optional': [
            {'DtlsSrtpKeyAgreement': true},
            {'googEchoCancellation': true},
            {'googNoiseSuppression': true},
            {'googAutoGainControl': true},
            {'googHighpassFilter': true},
          ],
        },
      );
      if (_closed) {
        try {
          await pc.close();
        } catch (_) {}
        return false;
      }
      _pc = pc;

      pc.onIceCandidate = _onLocalCandidate;
      pc.onConnectionState = (state) {
        log?.call('pc state: $state');
        if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
          // ICE 连通后只上报一次 media_ready；迟到/重复的状态回调不再发。
          if (!_closed && !_readySent) {
            _readySent = true;
            unawaited(_send('media_ready', {'ready': true}));
          }
        }
      };

      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': {
          'echoCancellation': true,
          'noiseSuppression': true,
          'autoGainControl': true,
          'channelCount': 1,
          'sampleRate': 48000,
        },
        'video': false,
      });
      if (_closed) {
        try {
          await stream.dispose();
        } catch (_) {}
        return false;
      }
      _localStream = stream;
      for (final track in stream.getAudioTracks()) {
        // 接通前保持静音：先关掉上行，等 Host 报 active 再打开。
        track.enabled = false;
        await pc.addTrack(track, stream);
      }

      // host 只 answer；即使接听方也由主控 createOffer。
      final offer = await pc.createOffer({
        'offerToReceiveAudio': true,
        'offerToReceiveVideo': false,
        'voiceActivityDetection': true,
      });
      await pc.setLocalDescription(offer);
      if (_closed) return false;
      final sdp = offer.sdp ?? '';
      if (sdp.isEmpty) {
        log?.call('media offer failed: empty SDP');
        await close();
        return false;
      }

      // Host MediaGuard 要求先 reserve（不带 generation），再接受 generation 1 的 offer。
      final reserved = await _send(
        'reserve',
        const <String, Object?>{},
        withGeneration: false,
      );
      if (!reserved) {
        log?.call('media reserve failed');
        await close();
        return false;
      }
      _reserved = true;
      if (_closed) {
        // 建立期间已被 close：补发 release 并放弃 offer。
        await close();
        return false;
      }
      final offered = await _send('offer', {'sdp': sdp});
      if (!offered) {
        log?.call('media offer failed');
        await close();
        return false;
      }
      _offerSent = true;
      // setLocalDescription 之后可能已开始收集候选；等 reserve+offer 发完再补发，
      // 避免 candidate 抢在 offer 之前被 Host MediaGuard 拒绝。
      if (_pendingCandidates.isNotEmpty) {
        unawaited(_drainPendingCandidates());
      }
      return true;
    } catch (error) {
      log?.call('media setup failed: $error');
      await close();
      return false;
    }
  }

  void _onLocalCandidate(RTCIceCandidate candidate) {
    final value = candidate.candidate;
    if (value == null || value.isEmpty || _closed) return;
    final payload = <String, Object?>{
      'candidate': value,
      'sdpMid': candidate.sdpMid ?? '',
      'sdpMLineIndex': candidate.sdpMLineIndex ?? 0,
      'usernameFragment': candidate.usernameFragment ?? '',
    };
    if (!_offerSent) {
      _pendingCandidates.add(payload);
      return;
    }
    unawaited(_send('candidate', payload));
  }

  Future<void> _drainPendingCandidates() async {
    while (_pendingCandidates.isNotEmpty && !_closed) {
      final payload = _pendingCandidates.removeAt(0);
      await _send('candidate', payload);
    }
  }

  /// 收到远端 SDP（正常链路是 Host 的 answer）。
  ///
  /// Direct v3 只允许 host→client 的 answer_sdp，client 不能回 answer_sdp；
  /// 若意外收到 offer，仅本地 createAnswer 作兼容，不再向 host 发 answer_sdp。
  Future<void> applyRemoteSdp(String sdp, String type) async {
    final pc = _pc;
    if (pc == null || _closed || sdp.isEmpty) return;
    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, type));
      // 远端描述生效后，才能把 answer 之前先到的 trickle candidate 交给 pc。
      _remoteSdpSet = true;
      await _drainPendingRemoteCandidates();
      if (type == 'offer') {
        final answer = await pc.createAnswer({'offerToReceiveAudio': true});
        await pc.setLocalDescription(answer);
        log?.call(
          'remote offer answered locally; answer_sdp is host-to-client only',
        );
      }
    } catch (error) {
      log?.call('applyRemoteSdp failed: $error');
    }
  }

  Future<void> addRemoteCandidate(
    String candidate, {
    String? sdpMid,
    int? sdpMLineIndex,
    String? usernameFragment,
  }) async {
    final pc = _pc;
    if (pc == null || _closed || candidate.isEmpty) return;
    final remote = _RemoteCandidate(
      candidate: candidate,
      sdpMid: sdpMid,
      sdpMLineIndex: sdpMLineIndex,
      usernameFragment: usernameFragment,
    );
    if (!_remoteSdpSet) {
      // host 的 trickle candidate 可能早于 answer_sdp 到达：先缓存（保留完整字段），
      // 等 applyRemoteSdp 成功后再 flush，不能提前丢弃或直接 addCandidate。
      _pendingRemoteCandidates.add(remote);
      return;
    }
    try {
      await pc.addCandidate(remote.toRtc());
    } catch (error) {
      log?.call('addCandidate failed: $error');
    }
  }

  Future<void> _drainPendingRemoteCandidates() async {
    final pc = _pc;
    if (pc == null || _closed) return;
    while (_pendingRemoteCandidates.isNotEmpty) {
      final remote = _pendingRemoteCandidates.removeAt(0);
      try {
        await pc.addCandidate(remote.toRtc());
      } catch (error) {
        log?.call('addCandidate failed: $error');
      }
    }
  }

  /// 上行门控：未接通时保持静音，精确 active 后才放行真人声音。
  Future<void> setMuted(bool muted) async {
    _muted = muted;
    final tracks = _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      track.enabled = !muted;
    }
  }

  Future<Map<String, dynamic>?> stats() async {
    final pc = _pc;
    if (pc == null) return null;
    final report = await pc.getStats();
    double? jitter;
    double? roundTrip;
    int? lost;
    for (final entry in report) {
      final values = entry.values;
      if (values['jitter'] is num) {
        jitter = (values['jitter'] as num).toDouble();
      }
      if (values['roundTripTime'] is num) {
        roundTrip = (values['roundTripTime'] as num).toDouble();
      }
      if (values['packetsLost'] is num) {
        lost = (values['packetsLost'] as num).toInt();
      }
    }
    return {'jitter': jitter, 'roundTripTime': roundTrip, 'packetsLost': lost};
  }

  /// 挂断/失败清理：先尽力发一次 `release`（reason=user_hangup），再释放 pc/stream。
  /// release 失败不阻塞后续释放；重复调用不会重复发送 release。
  Future<void> close() async {
    _closed = true;
    final pc = _pc;
    _pc = null;
    final stream = _localStream;
    _localStream = null;
    _pendingCandidates.clear();
    _pendingRemoteCandidates.clear();
    if (_reserved && !_releaseSent) {
      _releaseSent = true;
      await _send('release', {'reason': 'user_hangup'});
    }
    try {
      await stream?.dispose();
    } catch (_) {}
    try {
      await pc?.close();
    } catch (_) {}
  }

  /// 通过现有原生桥 `clientSend` 发送 Direct v3 media op。
  /// Go `ClientControlPlane.send` 自动补 sessionId/generation，media op 不带 requestId。
  Future<bool> _send(
    String op,
    Map<String, Object?> args, {
    bool withGeneration = true,
  }) async {
    final session = _sessionId;
    if (session == null) return false;
    final payload = <String, Object?>{
      'op': op,
      'sessionId': session,
      if (withGeneration) 'generation': _generation,
      'args': jsonEncode(args),
    };
    try {
      final result = await bridge.invoke('clientSend', payload);
      if (result == null) {
        log?.call('media $op failed: native bridge unavailable');
        return false;
      }
      if (result['ok'] == false) {
        final code = result['code'] ?? '';
        final message = result['message'] ?? '';
        log?.call('media $op failed: $code $message'.trim());
        return false;
      }
      return true;
    } catch (error) {
      log?.call('media $op failed: $error');
      return false;
    }
  }
}

/// 解耦 pc 的缓存远端候选（保留完整 trickle 字段，等 remote description 后重放）。
class _RemoteCandidate {
  const _RemoteCandidate({
    required this.candidate,
    required this.sdpMid,
    required this.sdpMLineIndex,
    required this.usernameFragment,
  });

  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;
  final String? usernameFragment;

  RTCIceCandidate toRtc() => RTCIceCandidate(
        candidate,
        sdpMid,
        sdpMLineIndex ?? 0,
        usernameFragment: usernameFragment,
      );
}

/// 便于在非 Web 平台跳过媒体初始化（测试与 Web 预览）。
bool get mediaSupported => !kIsWeb;

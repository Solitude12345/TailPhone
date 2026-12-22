package app.tailphone.direct.host;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.Binder;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Process;
import android.os.SystemClock;

import app.tailphone.direct.BuildConfig;
import app.tailphone.direct.role.RoleManager;
import app.tailphone.direct.service.HostService;

/**
 * Same-UID Binder handoff between the ordinary process and the :privileged instrumentation process.
 *
 * Authority: app.tailphone.direct.bridge (generated from ${applicationId}), protected by android.permission.DUMP.
 * Runtime checks on every call():
 *  - attach / deactivate(release) / status: caller UID must be this APK UID;
 *  - status / deactivate: shell UID 2000 is additionally accepted for ADB activation & lifecycle diagnostics;
 *  - attach is accepted only when role == HOST, switchState == IDLE and versionCode matches the instrumentation;
 *    client / unhosted / recovering states reject attach, and attach never starts HostService by itself;
 *  - deactivate destroys the remote binder and waits (bounded) for the privileged process to die;
 *  - no business API is exposed: only fixed lifecycle methods, no telephone numbers / SMS / commands.
 */
public final class BridgeProvider extends ContentProvider {
    static volatile IBinder bridge;
    static volatile long bridgeGeneration = -1L;
    static volatile long attachedAt = 0L;

    public static IBinder currentBridge() {
        return bridge;
    }

    public static long currentBridgeGeneration() {
        return bridgeGeneration;
    }

    @Override
    public boolean onCreate() {
        return true;
    }

    @Override
    public Bundle call(String method, String arg, Bundle extras) {
        Context context = getContext();
        if (context == null) throw new IllegalStateException("Provider context unavailable");
        RoleManager roles = RoleManager.get(context);
        int callingUid = Binder.getCallingUid();

        // shell 仅可查询生命周期状态或停用特权桥（ADB 激活流程使用）。
        if (callingUid == 2000) {
            if ("status".equals(method)) return status(context, roles);
            if ("deactivate".equals(method)) return deactivate(context, roles);
        }
        if (callingUid != Process.myUid()) {
            throw new SecurityException("Only this APK UID may use the bridge");
        }
        if ("status".equals(method)) return status(context, roles);
        if ("attach".equals(method)) return attach(context, roles, extras);
        if ("deactivate".equals(method) || "release".equals(method)) {
            if (!roles.isHostRole()) throw new SecurityException("Bridge deactivation requires host role");
            return deactivate(context, roles);
        }
        throw new IllegalArgumentException("Unsupported bridge method");
    }

    private static Bundle attach(Context context, RoleManager roles, Bundle extras) {
        if (extras == null) throw new IllegalArgumentException("Invalid handoff");
        Bundle result = new Bundle();
        result.putInt("version", BuildConfig.VERSION_CODE);
        if (extras.getInt("version", -1) != BuildConfig.VERSION_CODE) {
            result.putBoolean("accepted", false);
            result.putString("reason", "version_mismatch");
            return result;
        }
        if (!roles.isBridgeAcceptable()) {
            // 主控/未托管/切换恢复中一律拒绝 attach，防止外部入口让主控模式拿到特权桥。
            result.putBoolean("accepted", false);
            result.putString("reason", roles.isHostRole() ? "recovering" : "role_forbidden");
            return result;
        }
        IBinder candidate = extras.getBinder("bridge");
        if (candidate == null || !candidate.isBinderAlive()) throw new IllegalArgumentException("Dead bridge");
        long generation = roles.currentGeneration();
        IBinder previous;
        synchronized (BridgeProvider.class) {
            previous = bridge;
            bridge = candidate;
            bridgeGeneration = generation;
            attachedAt = SystemClock.elapsedRealtime();
        }
        // 同一时刻只保留一个特权 Instrumentation；旧 Binder 若仍存活则终止其进程。
        if (previous != null && previous != candidate && previous.isBinderAlive()) {
            long identity = Binder.clearCallingIdentity();
            try {
                IHostBridge.Stub.asInterface(previous).destroy();
            } catch (Throwable ignored) {
            } finally {
                Binder.restoreCallingIdentity(identity);
            }
        }
        result.putBoolean("accepted", true);
        result.putLong("generation", generation);
        result.putString("role", "host");
        // 仅在有已运行的 HostService 时唤醒绑定；绝不在这里 startForegroundService。
        HostService.onBridgeAvailable();
        return result;
    }

    /** 普通进程内直接查询（避免 Application.onCreate 阶段 ContentResolver 自调用死锁）。 */
    public static Bundle statusBundle(Context context) {
        return status(context, RoleManager.get(context));
    }

    private static Bundle status(Context context, RoleManager roles) {
        Bundle out = new Bundle();
        IBinder current = bridge;
        long generation = roles.currentGeneration();
        boolean host = roles.isHostRole();
        boolean idle = roles.isSwitchIdle();
        boolean alive = host && idle && current != null && current.isBinderAlive() && bridgeGeneration == generation;
        if (current != null && !current.isBinderAlive()) {
            synchronized (BridgeProvider.class) {
                if (bridge == current) {
                    bridge = null;
                    bridgeGeneration = -1L;
                    attachedAt = 0L;
                }
            }
        }
        out.putBoolean("activated", alive);
        out.putString("privilege", HostService.bridgeState());
        out.putString("connection", HostService.connectionState());
        out.putString("media", HostService.mediaState());
        out.putString("role", roles.roleName());
        out.putBoolean("hosting", roles.isHostingRequested());
        out.putLong("generation", generation);
        out.putInt("version", BuildConfig.VERSION_CODE);
        out.putLong("attachedAt", attachedAt);
        return out;
    }

    /** 普通进程内直接停用特权桥（同一 UID，由 RoleManager 在角色退出/恢复/停用托管时调用）。 */
    public static Bundle deactivateDirect(Context context) {
        return deactivate(context, RoleManager.get(context));
    }

    private static Bundle deactivate(Context context, RoleManager roles) {
        IBinder current;
        synchronized (BridgeProvider.class) {
            current = bridge;
            bridge = null;
            bridgeGeneration = -1L;
            attachedAt = 0L;
        }
        if (current != null) {
            long identity = Binder.clearCallingIdentity();
            try {
                IHostBridge.Stub.asInterface(current).destroy();
            } catch (Throwable ignored) {
                // destroy() 内对端进程自杀，DeadObjectException 属于预期。
            } finally {
                Binder.restoreCallingIdentity(identity);
            }
            long deadline = SystemClock.uptimeMillis() + 900L;
            while (current.isBinderAlive() && SystemClock.uptimeMillis() < deadline) {
                try {
                    Thread.sleep(20L);
                } catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    break;
                }
            }
        }
        // 仅在 HostService 仍运行时才会通知 RoleManager；已停止时为空操作。
        HostService.onBridgeLost("特权桥已停用");
        Bundle out = new Bundle();
        boolean alive = current != null && current.isBinderAlive();
        out.putBoolean("released", !alive);
        out.putBoolean("binderAlive", alive);
        out.putBoolean("activated", false);
        out.putLong("generation", roles.currentGeneration());
        return out;
    }

    @Override
    public Cursor query(Uri u, String[] p, String s, String[] a, String o) {
        throw new UnsupportedOperationException();
    }

    @Override
    public String getType(Uri u) {
        return null;
    }

    @Override
    public Uri insert(Uri u, ContentValues v) {
        throw new UnsupportedOperationException();
    }

    @Override
    public int delete(Uri u, String s, String[] a) {
        throw new UnsupportedOperationException();
    }

    @Override
    public int update(Uri u, ContentValues v, String s, String[] a) {
        throw new UnsupportedOperationException();
    }
}

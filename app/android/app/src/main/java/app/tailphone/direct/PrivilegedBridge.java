package app.tailphone.direct;

import android.os.Binder;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Parcel;
import android.os.RemoteException;

import org.json.JSONObject;

import java.util.concurrent.FutureTask;
import java.util.concurrent.TimeUnit;

import app.tailphone.direct.host.IHostBridge;
import app.tailphone.direct.host.IHostEvents;
import app.tailphone.direct.telephony.ShellPlatform;
import app.tailphone.direct.telephony.TelephonyCore;

/**
 * Binder exposed by the :privileged instrumentation process. Created with AMS-delegated shell permissions.
 * No socket listener, no subprocess and no business API of its own: all calls go through TelephonyCore's
 * fixed wire protocol (TelephonyCore.request validates allowed fields/operations).
 * Only this APK UID (the ordinary process) may call onTransact.
 */
public final class PrivilegedBridge extends IHostBridge.Stub {
    private volatile TelephonyCore core;
    private volatile IHostEvents events;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final int ownerUid;

    public PrivilegedBridge(int ownerUid) {
        this.ownerUid = ownerUid;
    }

    @Override
    public boolean onTransact(int code, Parcel data, Parcel reply, int flags) throws RemoteException {
        if (Binder.getCallingUid() != ownerUid) {
            throw new SecurityException("Only the TailPhone APK UID may use this bridge");
        }
        return super.onTransact(code, data, reply, flags);
    }

    @Override
    public synchronized void initialize(IHostEvents events) {
        if (ShellPlatform.instrumentedContext == null) throw new SecurityException("Shell permission adoption required");
        this.events = events;
        TelephonyCore.Events target = new TelephonyCore.Events() {
            public void event(JSONObject value) {
                try {
                    IHostEvents sink = PrivilegedBridge.this.events;
                    if (sink != null) sink.event(value.toString());
                } catch (RemoteException error) {
                    disconnect();
                }
            }

            public void pcm(byte[] value) {
                try {
                    IHostEvents sink = PrivilegedBridge.this.events;
                    if (sink != null) sink.pcm(value);
                } catch (RemoteException error) {
                    disconnect();
                }
            }
        };
        if (core != null) {
            core.events = target;
            return;
        }
        // PhoneStateListener must be constructed on the privileged main looper.
        FutureTask<TelephonyCore> init = new FutureTask<>(() -> new TelephonyCore(target, id -> {
            IHostEvents sink = PrivilegedBridge.this.events;
            if (sink == null) throw new IllegalStateException("Host journal unavailable");
            return sink.markAttempt(id);
        }));
        main.post(init);
        try {
            core = init.get(15, TimeUnit.SECONDS);
        } catch (Exception error) {
            throw new IllegalStateException(TelephonyCore.error(error));
        }
    }

    @Override
    public synchronized String request(String json) {
        long identity = Binder.clearCallingIdentity();
        String id = "";
        try {
            if (core == null) throw new IllegalStateException("Bridge is not initialized");
            JSONObject value = new JSONObject(json);
            id = value.optString("id");
            return TelephonyCore.json("v", 1, "t", "result", "id", id, "ok", true, "data", core.request(value)).toString();
        } catch (Exception error) {
            return TelephonyCore.json("v", 1, "t", "result", "id", id, "ok", false, "error", TelephonyCore.error(error)).toString();
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
    }

    @Override
    public void pcm(byte[] frame) {
        long identity = Binder.clearCallingIdentity();
        try {
            TelephonyCore value = core;
            if (value != null) value.acceptPcm(frame);
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
    }

    @Override
    public void disconnect() {
        events = null;
        TelephonyCore value = core;
        if (value != null) value.disconnect();
    }

    @Override
    public void destroy() {
        android.os.Process.killProcess(android.os.Process.myPid());
    }
}

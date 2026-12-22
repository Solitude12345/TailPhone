package app.tailphone.direct;

import android.app.Instrumentation;
import android.app.UiAutomation;
import android.net.Uri;
import android.os.Bundle;
import android.util.Log;

import app.tailphone.direct.telephony.ShellPlatform;

/**
 * Zygote-owned process app.tailphone.direct:privileged; AMS retains shell delegation until this instrumentation ends.
 * Started only by ADB (`am instrument ... app.tailphone.direct/.HostInstrumentation`), never by the app itself.
 * On attach, BridgeProvider checks the same APK UID plus role==HOST and generation; if the app is in client /
 * unhosted mode the instrumentation exits immediately so no privileged process lingers.
 */
public final class HostInstrumentation extends Instrumentation {
    private static final String TAG = "TailPhonePrivilege";

    @Override
    public void onCreate(Bundle arguments) {
        start();
    }

    @Override
    public void onStart() {
        try {
            // --no-restart keeps the UI process alive when this process exits. Its already-created VM
            // needs local non-SDK access; system permission checks remain enforced.
            if (!org.lsposed.hiddenapibypass.HiddenApiBypass.addHiddenApiExemptions(
                    "Landroid/app/", "Landroid/os/", "Landroid/content/", "Landroid/telephony/",
                    "Landroid/telecom/", "Lcom/android/internal/")) {
                throw new IllegalStateException("Framework API access unavailable");
            }
            UiAutomation automation = getUiAutomation(UiAutomation.FLAG_DONT_USE_ACCESSIBILITY);
            if (automation == null) throw new IllegalStateException("UiAutomation unavailable");
            automation.adoptShellPermissionIdentity();
            ShellPlatform.instrumentation = this;
            ShellPlatform.instrumentedContext = getTargetContext();
            if (getTargetContext().checkSelfPermission("android.permission.CAPTURE_AUDIO_OUTPUT") != 0) {
                throw new SecurityException("Shell capture permission unavailable");
            }
            PrivilegedBridge bridge = new PrivilegedBridge(android.os.Process.myUid());
            Uri uri = Uri.parse("content://" + getTargetContext().getPackageName() + ".bridge");
            int recoveringRetries = 0;
            while (true) {
                try {
                    Bundle extras = new Bundle();
                    extras.putBinder("bridge", bridge);
                    extras.putInt("version", BuildConfig.VERSION_CODE);
                    Bundle result = getTargetContext().getContentResolver().call(uri, "attach", null, extras);
                    if (result == null) throw new IllegalStateException("Bridge attach returned null");
                    if (!result.getBoolean("accepted", false)) {
                        String reason = result.getString("reason", "unknown");
                        bridge.disconnect();
                        if ("role_forbidden".equals(reason) || "version_mismatch".equals(reason)) {
                            Log.i(TAG, "Privileged bridge rejected (" + reason + "); exiting instrumentation");
                            finishQuietly(0, null);
                            return;
                        }
                        if ("recovering".equals(reason)) {
                            if (++recoveringRetries <= 5) {
                                Thread.sleep(1000L);
                                continue;
                            }
                            Log.i(TAG, "App still recovering; exiting instrumentation");
                            finishQuietly(0, null);
                            return;
                        }
                        throw new IllegalStateException("Bridge attach rejected: " + reason);
                    }
                    recoveringRetries = 0;
                } catch (Exception error) {
                    bridge.disconnect();
                    Log.e(TAG, "Binder handoff failed", error);
                }
                Thread.sleep(3000L);
            }
        } catch (Throwable error) {
            Log.e(TAG, "Privilege process failed", error);
            Bundle result = new Bundle();
            result.putString("error", error.toString());
            finishQuietly(1, result);
        }
    }

    /**
     * Instrumentation.finish() disconnects the process-wide UiAutomation, and that throws
     * IllegalStateException("Cannot call disconnect() while connecting UiAutomation") when
     * getUiAutomation() failed while the connection was still being established. Letting it
     * escape turns a recoverable privilege failure into a hard crash of whatever process the
     * instrumentation landed in, and leaves AccessibilityManagerService holding a stale
     * UiAutomation registration that blocks every later activation until the device reboots.
     */
    private void finishQuietly(int resultCode, Bundle results) {
        try {
            finish(resultCode, results);
        } catch (Throwable finishError) {
            Log.e(TAG, "finish() failed; instrumentation may linger", finishError);
        }
    }
}

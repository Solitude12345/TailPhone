package app.tailphone.direct;

import android.app.Service;
import android.content.Intent;
import android.os.Binder;
import android.os.IBinder;
import android.os.Process;

/**
 * Fixed shell-only lifecycle entry running in :privileged; creates the privileged process before
 * `am instrument --no-restart`. Exported with android.permission.DUMP, additionally checks caller UID.
 * Does no work, accepts no parameters, returns START_NOT_STICKY.
 */
public final class PrivilegeAnchor extends Service {
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        int caller = Binder.getCallingUid();
        // shell(2000) 或 system(1000) 可能出现在不同 ROM 的 am startservice 派发路径；其余 UID 一律忽略。
        if (caller != 2000 && caller != 1000 && caller != Process.myUid()) {
            return START_NOT_STICKY;
        }
        return START_NOT_STICKY;
    }
}

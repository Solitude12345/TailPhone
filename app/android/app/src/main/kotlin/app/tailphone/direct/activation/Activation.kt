package app.tailphone.direct.activation

/**
 * 被控端 ADB 激活命令（由 adb shell 在电脑端执行，不需要 root）。
 *
 * 命令分三步：
 *  1. 将应用加入 Doze 白名单并允许后台运行；
 *  2. 若 BridgeProvider 尚未报告 activated=true，则先拉起 :privileged 的 PrivilegeAnchor，
 *     再以 `am instrument -w` 启动 HostInstrumentation（zygote 子进程，继承 shell 委派）。
 *  Instrumentation 只把 binder 交给同 UID 的 BridgeProvider，不监听端口、不接受业务参数。
 *
 * 注意**不要**加 `--no-restart`：Android 12 上加了它 AMS 会忽略 AndroidManifest 里的
 * `android:targetProcesses`，把 instrumentation 塞进主进程 app.tailphone.direct，
 * 特权桥一旦失败就会连带打挂正在运行的 App。
 *
 * 有 root 的用户不需要这条命令：App 会用 `su -c` 自己执行等价脚本，
 * 见 app.tailphone.direct.privilege.RootActivationChannel。
 */
object Activation {
    const val PACKAGE = "app.tailphone.direct"

    fun startCommand(packageName: String = PACKAGE): String =
        "adb shell 'dumpsys deviceidle whitelist +$packageName && appops set $packageName RUN_ANY_IN_BACKGROUND allow && " +
            "(content call --uri content://$packageName.bridge --method status | grep -q activated=true || " +
            "(am startservice -n $packageName/.PrivilegeAnchor && " +
            "nohup am instrument -w $packageName/.HostInstrumentation </dev/null >>/data/local/tmp/tailphone-host.log 2>&1 &))'"
}

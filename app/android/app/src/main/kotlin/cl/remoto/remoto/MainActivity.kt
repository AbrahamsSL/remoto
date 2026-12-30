package cl.remoto.remoto

import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        VpnNetworkMonitor.install(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "remoto/host")
            .setMethodCallHandler { call, result ->
                val control = ControlService.instance
                when (call.method) {
                    "controlEnabled" -> result.success(control != null)
                    "openAccessibility" -> {
                        startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                        result.success(null)
                    }
                    "keepScreenOn" -> {
                        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        if (call.arguments == true) {
                            window.addFlags(flag)
                        } else {
                            window.clearFlags(flag)
                        }
                        result.success(null)
                    }
                    "startForeground" -> {
                        // Responder recién cuando el servicio esté en primer
                        // plano: Android 14 no deja capturar antes.
                        ShareService.onStarted = { result.success(null) }
                        val intent = Intent(this, ShareService::class.java)
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                    }
                    "stopForeground" -> {
                        stopService(Intent(this, ShareService::class.java))
                        result.success(null)
                    }
                    "gesture" -> {
                        val path = call.argument<List<Double>>("path")
                        val ms = call.argument<Int>("ms")
                        if (path != null && ms != null) control?.gesture(path, ms.toLong())
                        result.success(null)
                    }
                    "nav" -> {
                        control?.navigate(call.arguments as? String)
                        result.success(null)
                    }
                    "text" -> {
                        (call.arguments as? String)?.let { control?.type(it) }
                        result.success(null)
                    }
                    "backspace" -> {
                        control?.backspace()
                        result.success(null)
                    }
                    "enter" -> {
                        control?.enter()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }
}

package cl.remoto.remoto

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import org.webrtc.NetworkChangeDetector
import org.webrtc.NetworkChangeDetectorFactory
import org.webrtc.NetworkMonitor
import org.webrtc.NetworkMonitorAutoDetect

/**
 * Hace que WebRTC anuncie la dirección de la VPN cuando hay una activa.
 *
 * WebRTC ata cada socket a su red y publica como dirección local la de la ruta
 * por defecto. Con una VPN que solo lleva parte del tráfico, como Tailscale, esa
 * ruta es la del Wi-Fi: el otro equipo nunca recibe la dirección 100.x. Sin
 * atarlos, cada socket conserva y anuncia la suya.
 *
 * WebRTC lo consulta al abrir cada socket, así que la VPN puede encenderse o
 * apagarse con la app abierta. El aviso de cambios de red sigue igual.
 */
class VpnAwareDetector(
    private val detector: NetworkChangeDetector,
    private val vpnActive: () -> Boolean,
) : NetworkChangeDetector by detector {
    // Aquí, WebRTC solo usa esto para decidir si ata los sockets.
    override fun supportNetworkCallback() =
        detector.supportNetworkCallback() && !vpnActive()
}

object VpnNetworkMonitor {
    private var installed = false

    /** Una vez por proceso y antes de la primera conexión: después, WebRTC falla. */
    fun install(context: Context) {
        if (installed) return
        installed = true
        val networks = context.applicationContext
            .getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        NetworkMonitor.getInstance().setNetworkChangeDetectorFactory(
            NetworkChangeDetectorFactory { observer, ctx ->
                VpnAwareDetector(NetworkMonitorAutoDetect(observer, ctx)) {
                    networks.getNetworkCapabilities(networks.activeNetwork)
                        ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
                }
            },
        )
    }
}

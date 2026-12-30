package cl.remoto.remoto

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.webrtc.NetworkChangeDetector
import org.webrtc.NetworkChangeDetector.ConnectionType

class VpnAwareDetectorTest {
    private class Fake(val supported: Boolean = true) : NetworkChangeDetector {
        var destroyed = false
        override fun getCurrentConnectionType() = ConnectionType.CONNECTION_WIFI
        override fun supportNetworkCallback() = supported
        override fun getActiveNetworkList() =
            emptyList<NetworkChangeDetector.NetworkInformation>()
        override fun destroy() {
            destroyed = true
        }
    }

    @Test
    fun `sigue a la VPN aunque cambie con la app abierta`() {
        var vpn = false
        val detector = VpnAwareDetector(Fake()) { vpn }
        assertTrue(detector.supportNetworkCallback())
        vpn = true
        assertFalse(detector.supportNetworkCallback())
        vpn = false
        assertTrue(detector.supportNetworkCallback())
    }

    @Test
    fun `no ata sockets si el equipo no lo permite`() {
        assertFalse(VpnAwareDetector(Fake(supported = false)) { false }.supportNetworkCallback())
    }

    @Test
    fun `con VPN sigue avisando los cambios de red`() {
        val real = Fake()
        val detector = VpnAwareDetector(real) { true }
        assertEquals(ConnectionType.CONNECTION_WIFI, detector.currentConnectionType)
        assertEquals(real.activeNetworkList, detector.activeNetworkList)
        detector.destroy()
        assertTrue(real.destroyed)
    }
}

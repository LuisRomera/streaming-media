package media.streaming.app

import media.streaming.app.core.ExitNodes
import media.streaming.app.core.Vpn
import media.streaming.app.core.json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.InetAddress

class VpnTest {
    @Test fun knowsTheAddressesOfTailscale() {
        for (a in listOf("100.64.0.1", "100.101.102.103", "100.127.255.254")) assertTrue(a, Vpn.isTailscale(InetAddress.getByName(a)))
        for (a in listOf("100.63.0.1", "100.128.0.1", "192.168.1.2", "10.0.0.1", "::1")) assertFalse(a, Vpn.isTailscale(InetAddress.getByName(a)))
    }

    @Test fun readsTheNodesOfTheServer() {
        val text = """{"installed":true,"signed_in":true,"connected":true,"nodes":[{"name":"home-nas","online":false,"in_use":true}]}"""
        val nodes = json.decodeFromString<ExitNodes>(text).nodes
        assertEquals("home-nas", nodes.single().name)
        assertFalse(nodes.single().online)
    }
}

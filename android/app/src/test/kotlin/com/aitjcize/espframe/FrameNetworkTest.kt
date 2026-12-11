package com.aitjcize.espframe

import com.aitjcize.espframe.FrameNetwork.Candidate
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class FrameNetworkTest {
    @Test
    fun picksTheNetworkOnTheFramesSubnet() {
        val networks = listOf(
            Candidate("office", listOf("10.0.0.7", "fe80::1"), internet = true),
            Candidate("frame", listOf("fe80::2", "192.168.4.2"), internet = false),
        )
        assertEquals("frame", FrameNetwork.pick(networks))
    }

    @Test
    fun aHomeNetworkOnTheSameSubnetIsNotTakenForTheFrame() {
        val networks = listOf(
            Candidate("home", listOf("192.168.4.20"), internet = true),
            Candidate("frame", listOf("192.168.4.2"), internet = false),
        )
        assertEquals("frame", FrameNetwork.pick(networks))
        // Before Android has checked the frame's for internet, the subnet decides
        assertEquals("home", FrameNetwork.pick(networks.take(1)))
    }

    @Test
    fun noFrameNetworkNoPick() {
        assertNull(
            FrameNetwork.pick(
                listOf(Candidate("home", listOf("192.168.40.5", "192.168.0.4"), internet = true)),
            ),
        )
        assertNull(FrameNetwork.pick(emptyList<Candidate<String>>()))
    }
}

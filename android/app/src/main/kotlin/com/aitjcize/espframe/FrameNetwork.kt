package com.aitjcize.espframe

// A frame's hotspot hands out addresses in 192.168.4.0/24 and serves at
// 192.168.4.1, so the WiFi network holding such an address is the frame's.
// A home router may use that subnet too (a phone on two WiFi networks at
// once): the frame's has no internet, so one without is preferred.
object FrameNetwork {
    data class Candidate<T>(val network: T, val addresses: List<String>, val internet: Boolean)

    fun <T> pick(candidates: List<Candidate<T>>): T? {
        val onSubnet = candidates.filter { c -> c.addresses.any { it.startsWith("192.168.4.") } }
        return (onSubnet.firstOrNull { !it.internet } ?: onSubnet.firstOrNull())?.network
    }
}

package com.miaomiaowux.app.rust.extensions

import com.miaomiaowux.app.rust.models.CIDR
import com.miaomiaowux.app.rust.models.VpnOptions
import java.math.BigInteger
import java.net.InetAddress

/** Express include minus exclude as ordinary CIDRs, including on Android 9–12. */
internal fun VpnOptions.effectiveRoutes(ipv6: Boolean): List<CIDR> {
    val bits = if (ipv6) 128 else 32
    fun read(values: List<String>): List<Pair<BigInteger, Int>> = values
        .filter { it.contains(':') == ipv6 }
        .map { raw ->
            val cidr = raw.toCIDR()
            require(cidr.address.address.size * 8 == bits && cidr.prefixLength in 0..bits)
            val suffix = bits - cidr.prefixLength
            BigInteger(1, cidr.address.address).shiftRight(suffix).shiftLeft(suffix) to cidr.prefixLength
        }
    val excluded = read(routeExcludeAddress.orEmpty())
    val includes = routeAddress.orEmpty()
    val included = if (includes.isEmpty()) listOf(BigInteger.ZERO to 0) else read(includes)
    val result = linkedSetOf<CIDR>()
    fun append(base: BigInteger, prefix: Int, cuts: List<Pair<BigInteger, Int>>) {
        val end = base + BigInteger.ONE.shiftLeft(bits - prefix)
        val inside = cuts.filter { (net, length) ->
            net < end && net + BigInteger.ONE.shiftLeft(bits - length) > base
        }
        if (inside.any { it.second <= prefix }) return
        if (inside.isEmpty()) {
            val bytes = base.toByteArray()
            val width = bits / 8
            val output = ByteArray(width)
            val count = minOf(bytes.size, width)
            bytes.copyInto(output, width - count, bytes.size - count)
            result += CIDR(InetAddress.getByAddress(output), prefix)
            return
        }
        append(base, prefix + 1, inside)
        append(base + BigInteger.ONE.shiftLeft(bits - prefix - 1), prefix + 1, inside)
    }
    for ((base, prefix) in included) append(base, prefix, excluded)
    return result.toList()
}

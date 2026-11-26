package com.illixion.convolution

import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

class DeviceSetupWireTest {
    @Test fun opensCryptoKitEnvelopeAndExchangesReplies() {
        // Generated with RAVEDeviceSetup's CryptoKit suite and context.
        // The recipient's fixture key belongs only to this test.
        val decoder = Base64.getDecoder()
        val suite = DeviceSetupWire.suite
        val recipient = suite.deserializePrivateKey(
            decoder.decode("AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA="),
            decoder.decode("B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw="),
        )
        val context = suite.setupBaseR(
            decoder.decode("a/pF+TypVIIyI0oHuHFSLTIblAFgBYNlNx6lE63QaQI="),
            recipient, DeviceSetupWire.info("Setup 1234ABCD"),
        )
        val request = context.open(ByteArray(0), decoder.decode(
            "s2avFAidlQnmJc+iCrMUwbhyIci+1K9YX4M+Kr1P6uyKzjhAAjNOD+wa3hjHofWpFfVLNz07xewxII4y8rZmQ2tQV4NbaC+WnTC8uofULFMzEW4c8Dqkeo2hqm8Az9HAkB/vnA==",
        ))
        assertEquals(
            """{"version":1,"stash":{"url":"http://stash.example","apiKey":"","transcoding":false}}""",
            String(request, Charsets.UTF_8),
        )
        val replyKey = context.export(DeviceSetupWire.replyContext, 32)
        fun decrypt(reply: ByteArray): String {
            val cipher = Cipher.getInstance("ChaCha20-Poly1305")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(replyKey, "ChaCha20"), IvParameterSpec(reply.copyOf(12)))
            return String(cipher.doFinal(reply, 12, reply.size - 12), Charsets.UTF_8)
        }
        val swiftReply = decoder.decode("q6urq6urq6urq6urtiDo1QjbLfyRQdldakA11BY4OqolwJcGRgoiEP3eVjwmXv7w7z9OXss0ZkPG1kNo")
        val expected = """{"ok":true,"message":"Received"}"""
        assertEquals(expected, decrypt(swiftReply))
        assertEquals(expected, decrypt(DeviceSetupWire.sealReply(expected.toByteArray(), replyKey)))
    }
}

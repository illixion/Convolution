package com.illixion.convolution.data

import java.util.concurrent.atomic.AtomicLong
import kotlinx.serialization.json.*

const val CORE_PROTOCOL_VERSION = 1

/** A command the Swift core refused or could not finish. [code] is stable; the message is for people. */
class CoreException(val code: String, message: String) : Exception(message) {
    /** The server refused the sign-in. */
    val isAuthFailure: Boolean get() = code == "http_401"
    /** The server could not be reached. */
    val isUnreachable: Boolean get() = code == "network" || code == "timeout"
}

/** Carries one UTF-8 JSON command to the Swift core and returns its reply. */
fun interface CoreTransport {
    suspend fun send(request: String): String
}

class CoreClient(private val transport: CoreTransport) {
    private val requests = AtomicLong()

    suspend fun call(operation: String, build: JsonObjectBuilder.() -> Unit = {}): JsonObject {
        val id = "k${requests.incrementAndGet()}"
        val request = buildJsonObject {
            put("protocolVersion", CORE_PROTOCOL_VERSION)
            put("operation", operation)
            put("requestID", id)
            build()
        }
        return decodeReply(transport.send(request.toString()), id)
    }
}

/** A reply's body, or the [CoreException] it describes. */
fun decodeReply(text: String, requestId: String? = null): JsonObject {
    val reply = parseObject(text) ?: throw CoreException("bad_reply", "The core's reply could not be read.")
    if (reply.int("protocolVersion") != CORE_PROTOCOL_VERSION) {
        throw CoreException("protocol", "Unsupported Swift core protocol version")
    }
    reply.string("error")?.let { throw CoreException(reply.string("errorCode") ?: "request_failed", it) }
    if (requestId != null && reply.string("requestID") != requestId) {
        throw CoreException("bad_reply", "The core answered a different request.")
    }
    return reply
}

internal fun parseObject(text: String): JsonObject? =
    try { Json.parseToJsonElement(text) as? JsonObject } catch (_: IllegalArgumentException) { null }

internal fun JsonObject.string(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull
internal fun JsonObject.int(key: String): Int? = (this[key] as? JsonPrimitive)?.intOrNull
internal fun JsonObject.long(key: String): Long? = (this[key] as? JsonPrimitive)?.longOrNull
internal fun JsonObject.double(key: String): Double? = (this[key] as? JsonPrimitive)?.doubleOrNull
internal fun JsonObject.bool(key: String): Boolean? = (this[key] as? JsonPrimitive)?.booleanOrNull
internal fun JsonObject.obj(key: String): JsonObject? = this[key] as? JsonObject
internal fun JsonObject.objects(key: String): List<JsonObject> =
    (this[key] as? JsonArray)?.filterIsInstance<JsonObject>().orEmpty()

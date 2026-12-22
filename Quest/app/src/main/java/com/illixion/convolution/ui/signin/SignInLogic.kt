package com.illixion.convolution.ui.signin

/** What stopped a sign-in, so that it can be put right. */
enum class SignInProblem { Unreachable, Refused, BadAddress, ServerError, Other }

fun signInProblem(code: String): SignInProblem = when {
    code == "network" || code == "timeout" -> SignInProblem.Unreachable
    code == "http_401" -> SignInProblem.Refused
    code == "invalid_address" || code == "invalid_command" -> SignInProblem.BadAddress
    code.startsWith("http_") -> SignInProblem.ServerError
    else -> SignInProblem.Other
}

/** A password may be empty; Jellyfin allows accounts without one. */
fun canSignIn(server: String, username: String, busy: Boolean) =
    !busy && server.isNotBlank() && username.isNotBlank()

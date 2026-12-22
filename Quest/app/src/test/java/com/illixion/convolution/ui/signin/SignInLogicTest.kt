package com.illixion.convolution.ui.signin

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SignInLogicTest {
    @Test fun failuresAreToldApart() {
        assertEquals(SignInProblem.Unreachable, signInProblem("network"))
        assertEquals(SignInProblem.Unreachable, signInProblem("timeout"))
        assertEquals(SignInProblem.Refused, signInProblem("http_401"))
        assertEquals(SignInProblem.ServerError, signInProblem("http_500"))
        assertEquals(SignInProblem.BadAddress, signInProblem("invalid_address"))
        assertEquals(SignInProblem.Other, signInProblem("bad_response"))
    }

    @Test fun signInNeedsAServerAndAUserButNotAPassword() {
        assertTrue(canSignIn("http://a", "me", busy = false))
        assertFalse(canSignIn("", "me", busy = false))
        assertFalse(canSignIn("http://a", "  ", busy = false))
        assertFalse(canSignIn("http://a", "me", busy = true))
    }
}

/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

package frauddetection

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class EntraAuthTest {
    @Test
    fun isEntraAuthOnlyMatchesEntra() {
        assertTrue(isEntraAuth("entra"))
        assertTrue(isEntraAuth("Entra"))
        assertFalse(isEntraAuth(null))
        assertFalse(isEntraAuth("plain"))
    }

    @Test
    fun eventHubsScopeUsesNamespaceHost() {
        val expected = "https://evhns-lab.servicebus.windows.net/.default"
        assertEquals(expected, eventHubsScope("evhns-lab.servicebus.windows.net:9093"))
        assertEquals(expected, eventHubsScope("[evhns-lab.servicebus.windows.net:9093]"))
        assertEquals(expected, eventHubsScope("evhns-lab.servicebus.windows.net:9093,other:9093"))
    }

    @Test
    fun entraKafkaPropertiesUseOAuthBearerOverTls() {
        val props = entraKafkaProperties()
        assertEquals("SASL_SSL", props["security.protocol"])
        assertEquals("OAUTHBEARER", props["sasl.mechanism"])
        assertEquals(EntraOAuthCallbackHandler::class.java.name, props["sasl.login.callback.handler.class"])
    }
}

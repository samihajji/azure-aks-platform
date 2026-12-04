/*
 * Copyright The OpenTelemetry Authors
 * SPDX-License-Identifier: Apache-2.0
 */

package frauddetection

import com.azure.core.credential.TokenCredential
import com.azure.core.credential.TokenRequestContext
import com.azure.identity.WorkloadIdentityCredentialBuilder
import org.apache.kafka.clients.CommonClientConfigs
import org.apache.kafka.common.config.SaslConfigs
import org.apache.kafka.common.security.auth.AuthenticateCallbackHandler
import org.apache.kafka.common.security.oauthbearer.OAuthBearerToken
import org.apache.kafka.common.security.oauthbearer.OAuthBearerTokenCallback
import javax.security.auth.callback.Callback
import javax.security.auth.callback.UnsupportedCallbackException
import javax.security.auth.login.AppConfigurationEntry

fun isEntraAuth(kafkaAuth: String?): Boolean = kafkaAuth.equals("entra", ignoreCase = true)

fun entraKafkaProperties(): Map<String, String> = mapOf(
    CommonClientConfigs.SECURITY_PROTOCOL_CONFIG to "SASL_SSL",
    SaslConfigs.SASL_MECHANISM to "OAUTHBEARER",
    SaslConfigs.SASL_JAAS_CONFIG to "org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule required;",
    SaslConfigs.SASL_LOGIN_CALLBACK_HANDLER_CLASS to EntraOAuthCallbackHandler::class.java.name,
)

// Event Hubs expects a token for its namespace: https://<namespace>.servicebus.windows.net/.default
fun eventHubsScope(bootstrapServers: String): String {
    val host = bootstrapServers.split(",").first().trim().removePrefix("[").removeSuffix("]").substringBefore(":")
    return "https://$host/.default"
}

/**
 * Supplies Microsoft Entra tokens from the AKS workload identity (AZURE_CLIENT_ID,
 * AZURE_TENANT_ID and AZURE_FEDERATED_TOKEN_FILE) to the Kafka OAUTHBEARER login.
 */
class EntraOAuthCallbackHandler : AuthenticateCallbackHandler {
    private val credential: TokenCredential by lazy { WorkloadIdentityCredentialBuilder().build() }
    private lateinit var scope: String

    override fun configure(configs: Map<String, *>, saslMechanism: String, jaasConfigEntries: List<AppConfigurationEntry>) {
        val servers = configs[CommonClientConfigs.BOOTSTRAP_SERVERS_CONFIG]
        scope = eventHubsScope(if (servers is List<*>) servers.joinToString(",") else servers.toString())
    }

    override fun handle(callbacks: Array<Callback>) {
        for (callback in callbacks) {
            if (callback !is OAuthBearerTokenCallback) {
                throw UnsupportedCallbackException(callback)
            }
            val token = credential.getTokenSync(TokenRequestContext().addScopes(scope))
            callback.token(EntraOAuthBearerToken(token.token, token.expiresAt.toInstant().toEpochMilli(), scope))
        }
    }

    override fun close() {}
}

private class EntraOAuthBearerToken(
    private val value: String,
    private val lifetimeMs: Long,
    private val scope: String,
) : OAuthBearerToken {
    override fun value(): String = value
    override fun scope(): Set<String> = setOf(scope)
    override fun lifetimeMs(): Long = lifetimeMs
    override fun principalName(): String = System.getenv("AZURE_CLIENT_ID") ?: groupID
    override fun startTimeMs(): Long? = null
}

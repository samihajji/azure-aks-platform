// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
package kafka

import (
	"context"
	"fmt"
	"net"
	"strings"
	"time"

	"github.com/Azure/azure-sdk-for-go/sdk/azcore"
	"github.com/Azure/azure-sdk-for-go/sdk/azcore/policy"
	"github.com/Azure/azure-sdk-for-go/sdk/azidentity"
	"github.com/IBM/sarama"
)

const tokenTimeout = 30 * time.Second

// IsEntraAuth reports whether KAFKA_AUTH selects Microsoft Entra authentication.
func IsEntraAuth(kafkaAuth string) bool {
	return strings.EqualFold(kafkaAuth, "entra")
}

// eventHubsScope returns the token scope of the Event Hubs namespace that
// serves the Kafka endpoint, e.g. https://<namespace>.servicebus.windows.net/.default
func eventHubsScope(broker string) string {
	host, _, err := net.SplitHostPort(broker)
	if err != nil {
		host = broker
	}
	return "https://" + host + "/.default"
}

type entraTokenProvider struct {
	cred  azcore.TokenCredential
	scope string
}

// Token returns the cached token; azidentity renews it before it expires.
func (p *entraTokenProvider) Token() (*sarama.AccessToken, error) {
	ctx, cancel := context.WithTimeout(context.Background(), tokenTimeout)
	defer cancel()

	token, err := p.cred.GetToken(ctx, policy.TokenRequestOptions{Scopes: []string{p.scope}})
	if err != nil {
		return nil, fmt.Errorf("failed to get Microsoft Entra token for Event Hubs: %w", err)
	}
	return &sarama.AccessToken{Token: token.Token}, nil
}

// configureEntraAuth enables TLS and SASL/OAUTHBEARER with the AKS workload
// identity (AZURE_CLIENT_ID, AZURE_TENANT_ID and AZURE_FEDERATED_TOKEN_FILE).
func configureEntraAuth(saramaConfig *sarama.Config, brokers []string) error {
	cred, err := azidentity.NewWorkloadIdentityCredential(nil)
	if err != nil {
		return fmt.Errorf("failed to create workload identity credential: %w", err)
	}

	saramaConfig.Net.TLS.Enable = true
	saramaConfig.Net.SASL.Enable = true
	saramaConfig.Net.SASL.Mechanism = sarama.SASLTypeOAuth
	saramaConfig.Net.SASL.TokenProvider = &entraTokenProvider{cred: cred, scope: eventHubsScope(brokers[0])}
	return nil
}

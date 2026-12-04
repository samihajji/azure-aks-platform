// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
package kafka

import (
	"context"
	"testing"
	"time"

	"github.com/Azure/azure-sdk-for-go/sdk/azcore"
	"github.com/Azure/azure-sdk-for-go/sdk/azcore/policy"
)

func TestIsEntraAuth(t *testing.T) {
	for value, want := range map[string]bool{"entra": true, "ENTRA": true, "": false, "plain": false} {
		if got := IsEntraAuth(value); got != want {
			t.Errorf("IsEntraAuth(%q) = %v, want %v", value, got, want)
		}
	}
}

func TestEventHubsScope(t *testing.T) {
	for broker, want := range map[string]string{
		"evhns-lab.servicebus.windows.net:9093": "https://evhns-lab.servicebus.windows.net/.default",
		"evhns-lab.servicebus.windows.net":      "https://evhns-lab.servicebus.windows.net/.default",
	} {
		if got := eventHubsScope(broker); got != want {
			t.Errorf("eventHubsScope(%q) = %q, want %q", broker, got, want)
		}
	}
}

type fakeCredential struct{ scopes []string }

func (f *fakeCredential) GetToken(_ context.Context, opts policy.TokenRequestOptions) (azcore.AccessToken, error) {
	f.scopes = opts.Scopes
	return azcore.AccessToken{Token: "token", ExpiresOn: time.Now().Add(time.Hour)}, nil
}

func TestEntraTokenProvider(t *testing.T) {
	cred := &fakeCredential{}
	provider := &entraTokenProvider{cred: cred, scope: "https://evhns-lab.servicebus.windows.net/.default"}

	token, err := provider.Token()
	if err != nil {
		t.Fatalf("Token() error = %v", err)
	}
	if token.Token != "token" {
		t.Errorf("Token() = %q, want %q", token.Token, "token")
	}
	if len(cred.scopes) != 1 || cred.scopes[0] != provider.scope {
		t.Errorf("GetToken scopes = %v, want [%s]", cred.scopes, provider.scope)
	}
}

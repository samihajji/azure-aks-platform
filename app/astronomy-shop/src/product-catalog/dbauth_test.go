// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
package main

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/Azure/azure-sdk-for-go/sdk/azcore"
	"github.com/Azure/azure-sdk-for-go/sdk/azcore/policy"
	"github.com/XSAM/otelsql"
	"github.com/lib/pq"
	semconv "go.opentelemetry.io/otel/semconv/v1.38.0"
)

func TestIsEntraAuth(t *testing.T) {
	for value, want := range map[string]bool{"entra": true, "Entra": true, "": false, "password": false} {
		if got := isEntraAuth(value); got != want {
			t.Errorf("isEntraAuth(%q) = %v, want %v", value, got, want)
		}
	}
}

func TestEntraDBConfigFromEnvDefaults(t *testing.T) {
	t.Setenv("DB_HOST", "psql.example.postgres.database.azure.com")
	t.Setenv("DB_PORT", "")
	t.Setenv("DB_NAME", "otel")
	t.Setenv("DB_USER", "id-product-catalog")
	t.Setenv("DB_SSLMODE", "")

	cfg, err := entraDBConfigFromEnv()
	if err != nil {
		t.Fatalf("entraDBConfigFromEnv() error = %v", err)
	}
	if cfg.Port != "5432" || cfg.SSLMode != "require" {
		t.Errorf("defaults = port %q sslmode %q, want 5432 and require", cfg.Port, cfg.SSLMode)
	}
}

func TestEntraDBConfigFromEnvMissing(t *testing.T) {
	t.Setenv("DB_HOST", "")
	t.Setenv("DB_NAME", "otel")
	t.Setenv("DB_USER", "")

	_, err := entraDBConfigFromEnv()
	if err == nil || !strings.Contains(err.Error(), "DB_HOST, DB_USER") {
		t.Fatalf("entraDBConfigFromEnv() error = %v, want DB_HOST and DB_USER reported", err)
	}
}

func TestEntraDBConfigDSNParsesWithPq(t *testing.T) {
	cfg := entraDBConfig{Host: "psql.example.com", Port: "6432", Name: "otel", User: `it's a\role`, SSLMode: "verify-full"}

	pqCfg, err := pq.NewConfig(cfg.dsn())
	if err != nil {
		t.Fatalf("pq.NewConfig() error = %v", err)
	}
	if pqCfg.Host != cfg.Host || pqCfg.Port != 6432 || pqCfg.Database != cfg.Name ||
		pqCfg.User != cfg.User || string(pqCfg.SSLMode) != cfg.SSLMode || pqCfg.Password != "" {
		t.Errorf("pq.NewConfig(%q) = %+v", cfg.dsn(), pqCfg)
	}
}

func TestEntraDBConfigAttributesDSN(t *testing.T) {
	cfg := entraDBConfig{Host: "psql.example.com", Port: "5432", Name: "otel", User: "u", SSLMode: "require"}

	attrs := otelsql.AttributesFromDSN(cfg.attributesDSN())
	if len(attrs) != 2 || attrs[0] != semconv.ServerAddress("psql.example.com") || attrs[1].Value.AsInt64() != 5432 {
		t.Errorf("AttributesFromDSN(%q) = %v", cfg.attributesDSN(), attrs)
	}
}

type fakeCredential struct {
	scopes []string
	err    error
}

func (f *fakeCredential) GetToken(_ context.Context, opts policy.TokenRequestOptions) (azcore.AccessToken, error) {
	f.scopes = opts.Scopes
	return azcore.AccessToken{}, f.err
}

func TestEntraConnectorRequestsPostgresScope(t *testing.T) {
	cred := &fakeCredential{err: errors.New("no token")}
	connector := &entraConnector{cred: cred}

	if _, err := connector.Connect(context.Background()); err == nil {
		t.Fatal("Connect() succeeded without a token")
	}
	if len(cred.scopes) != 1 || cred.scopes[0] != postgresEntraScope {
		t.Errorf("GetToken scopes = %v, want [%s]", cred.scopes, postgresEntraScope)
	}
}

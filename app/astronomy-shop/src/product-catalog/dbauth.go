// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
package main

import (
	"context"
	"database/sql/driver"
	"fmt"
	"net"
	"os"
	"strings"

	"github.com/Azure/azure-sdk-for-go/sdk/azcore"
	"github.com/Azure/azure-sdk-for-go/sdk/azcore/policy"
	"github.com/Azure/azure-sdk-for-go/sdk/azidentity"
	"github.com/lib/pq"
)

// postgresEntraScope is the token scope for Azure Database for PostgreSQL
// flexible server with Microsoft Entra authentication.
const postgresEntraScope = "https://ossrdbms-aad.database.windows.net/.default"

// isEntraAuth reports whether DB_AUTH selects Microsoft Entra authentication.
func isEntraAuth(dbAuth string) bool {
	return strings.EqualFold(dbAuth, "entra")
}

// entraDBConfig holds the connection settings used with DB_AUTH=entra.
type entraDBConfig struct {
	Host    string
	Port    string
	Name    string
	User    string
	SSLMode string
}

func entraDBConfigFromEnv() (entraDBConfig, error) {
	cfg := entraDBConfig{
		Host:    os.Getenv("DB_HOST"),
		Port:    os.Getenv("DB_PORT"),
		Name:    os.Getenv("DB_NAME"),
		User:    os.Getenv("DB_USER"),
		SSLMode: os.Getenv("DB_SSLMODE"),
	}
	if cfg.Port == "" {
		cfg.Port = "5432"
	}
	if cfg.SSLMode == "" {
		cfg.SSLMode = "require"
	}

	var missing []string
	for _, required := range []struct{ key, value string }{
		{"DB_HOST", cfg.Host}, {"DB_NAME", cfg.Name}, {"DB_USER", cfg.User},
	} {
		if required.value == "" {
			missing = append(missing, required.key)
		}
	}
	if len(missing) > 0 {
		return cfg, fmt.Errorf("environment variables required with DB_AUTH=entra are not set: %s", strings.Join(missing, ", "))
	}
	return cfg, nil
}

// dsn returns a key/value connection string without a password.
func (c entraDBConfig) dsn() string {
	return fmt.Sprintf("host=%s port=%s dbname=%s user=%s sslmode=%s",
		quoteDSNValue(c.Host), quoteDSNValue(c.Port), quoteDSNValue(c.Name),
		quoteDSNValue(c.User), quoteDSNValue(c.SSLMode))
}

// attributesDSN returns a credential-free URL used only to derive span attributes.
func (c entraDBConfig) attributesDSN() string {
	return fmt.Sprintf("postgres://%s/%s", net.JoinHostPort(c.Host, c.Port), c.Name)
}

func quoteDSNValue(value string) string {
	value = strings.ReplaceAll(value, `\`, `\\`)
	value = strings.ReplaceAll(value, `'`, `\'`)
	return "'" + value + "'"
}

// entraConnector opens each new physical connection with a Microsoft Entra
// access token as the password. azidentity caches the token and requests a
// new one before it expires, so every connection gets a valid token.
type entraConnector struct {
	cfg  pq.Config
	cred azcore.TokenCredential
}

func (c *entraConnector) Connect(ctx context.Context) (driver.Conn, error) {
	token, err := c.cred.GetToken(ctx, policy.TokenRequestOptions{Scopes: []string{postgresEntraScope}})
	if err != nil {
		return nil, fmt.Errorf("failed to get Microsoft Entra token for PostgreSQL: %w", err)
	}

	cfg := c.cfg.Clone()
	cfg.Password = token.Token
	connector, err := pq.NewConnectorConfig(cfg)
	if err != nil {
		return nil, err
	}
	return connector.Connect(ctx)
}

func (c *entraConnector) Driver() driver.Driver {
	return &pq.Driver{}
}

// newEntraConnector builds a connector that authenticates with the AKS
// workload identity (AZURE_CLIENT_ID, AZURE_TENANT_ID and
// AZURE_FEDERATED_TOKEN_FILE). It also returns a credential-free DSN for the
// OpenTelemetry span attributes.
func newEntraConnector() (driver.Connector, string, error) {
	dbCfg, err := entraDBConfigFromEnv()
	if err != nil {
		return nil, "", err
	}

	pqCfg, err := pq.NewConfig(dbCfg.dsn())
	if err != nil {
		return nil, "", fmt.Errorf("invalid database settings: %w", err)
	}

	cred, err := azidentity.NewWorkloadIdentityCredential(nil)
	if err != nil {
		return nil, "", fmt.Errorf("failed to create workload identity credential: %w", err)
	}

	return &entraConnector{cfg: pqCfg, cred: cred}, dbCfg.attributesDSN(), nil
}

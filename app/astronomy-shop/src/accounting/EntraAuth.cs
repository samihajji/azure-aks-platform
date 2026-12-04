// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0

using Azure.Core;
using Azure.Identity;
using Confluent.Kafka;
using Npgsql;

namespace Accounting;

internal static class EntraAuth
{
    private const string PostgresScope = "https://ossrdbms-aad.database.windows.net/.default";

    private static readonly Lazy<TokenCredential> Credential = new(() => new WorkloadIdentityCredential());

    private static readonly Lazy<NpgsqlDataSource> PostgresDataSourceLazy = new(BuildPostgresDataSource);

    public static bool IsEnabled(string variable) =>
        string.Equals(Environment.GetEnvironmentVariable(variable), "entra", StringComparison.OrdinalIgnoreCase);

    public static bool DbEnabled => IsEnabled("DB_AUTH");

    public static bool KafkaEnabled => IsEnabled("KAFKA_AUTH");

    public static NpgsqlDataSource PostgresDataSource => PostgresDataSourceLazy.Value;

    private static NpgsqlDataSource BuildPostgresDataSource()
    {
        var connectionString = new NpgsqlConnectionStringBuilder
        {
            Host = RequiredEnv("DB_HOST"),
            Port = int.Parse(Environment.GetEnvironmentVariable("DB_PORT") is { Length: > 0 } port ? port : "5432"),
            Database = RequiredEnv("DB_NAME"),
            Username = RequiredEnv("DB_USER"),
            SslMode = Enum.Parse<SslMode>(
                (Environment.GetEnvironmentVariable("DB_SSLMODE") is { Length: > 0 } sslMode ? sslMode : "require").Replace("-", ""),
                ignoreCase: true),
        };

        // Azure.Identity caches the token and renews it before it expires, so polling it often is cheap.
        var dataSourceBuilder = new NpgsqlDataSourceBuilder(connectionString.ConnectionString);
        dataSourceBuilder.UsePeriodicPasswordProvider(
            async (_, cancellationToken) =>
                (await Credential.Value.GetTokenAsync(new TokenRequestContext([PostgresScope]), cancellationToken)).Token,
            successRefreshInterval: TimeSpan.FromMinutes(5),
            failureRefreshInterval: TimeSpan.FromSeconds(10));

        return dataSourceBuilder.Build();
    }

    public static void ConfigureKafka(ClientConfig config)
    {
        config.SecurityProtocol = SecurityProtocol.SaslSsl;
        config.SaslMechanism = SaslMechanism.OAuthBearer;
    }

    // Event Hubs expects a token for its namespace: https://<namespace>.servicebus.windows.net/.default
    public static string EventHubsScope(string bootstrapServers)
    {
        var firstServer = bootstrapServers.Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries)[0];
        var host = firstServer.Split(':')[0];
        return $"https://{host}/.default";
    }

    public static void RefreshKafkaToken(IClient client, string scope)
    {
        try
        {
            var token = Credential.Value.GetToken(new TokenRequestContext([scope]), CancellationToken.None);
            client.OAuthBearerSetToken(
                token.Token,
                token.ExpiresOn.ToUnixTimeMilliseconds(),
                Environment.GetEnvironmentVariable("AZURE_CLIENT_ID") ?? "accounting");
        }
        catch (Exception ex)
        {
            client.OAuthBearerSetTokenFailure(ex.Message);
        }
    }

    private static string RequiredEnv(string variable) =>
        Environment.GetEnvironmentVariable(variable) is { Length: > 0 } value
            ? value
            : throw new InvalidOperationException($"The {variable} environment variable is required with DB_AUTH=entra.");
}

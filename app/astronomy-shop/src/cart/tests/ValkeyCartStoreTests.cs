// Copyright The OpenTelemetry Authors
// SPDX-License-Identifier: Apache-2.0
using cart.cartstore;
using Xunit;

namespace cart.tests;

public class ValkeyCartStoreTests
{
    [Theory]
    [InlineData("entra", true)]
    [InlineData("Entra", true)]
    [InlineData("", false)]
    [InlineData(null, false)]
    [InlineData("password", false)]
    public void IsEntraAuth_OnlyMatchesEntra(string redisAuth, bool expected)
    {
        Assert.Equal(expected, ValkeyCartStore.IsEntraAuth(redisAuth));
    }

    [Fact]
    public void BuildConnectionString_Default_KeepsUpstreamPlaintextSettings()
    {
        Assert.Equal(
            "valkey-cart:6379,ssl=false,allowAdmin=true,abortConnect=false",
            ValkeyCartStore.BuildConnectionString("valkey-cart:6379", useEntraAuth: false));
    }

    [Fact]
    public void BuildConnectionString_Entra_EnablesTls()
    {
        Assert.Equal(
            "amr.swedencentral.redis.azure.net:10000,ssl=true,allowAdmin=true,abortConnect=false",
            ValkeyCartStore.BuildConnectionString("amr.swedencentral.redis.azure.net:10000", useEntraAuth: true));
    }
}

using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.CompilerServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization;
using Glossa.Core;

namespace Glossa.Engines;

public static class ChatGptClientConfig
{
    public const string RegistrationClientId = "dynamic_agent_client";
    public const string Resource = "https://api.openai.com/v1";
    public const string AuthorizeEndpoint = "https://auth.openai.com/api/accounts/authorize";
    public const string TokenEndpoint = "https://auth.openai.com/api/accounts/oauth/token";
    public const string JwksEndpoint = "https://auth.openai.com/.well-known/jwks.json";
    public const string OpenIdConfigEndpoint = "https://auth.openai.com/.well-known/openid-configuration";
    public const string ModelsEndpoint = "https://api.openai.com/v1/models";
    public const string ResponsesEndpoint = "https://api.openai.com/v1/responses";
}

public static class OAuthPkce
{
    public static string Base64UrlEncode(ReadOnlySpan<byte> bytes) =>
        Convert.ToBase64String(bytes)
            .TrimEnd('=')
            .Replace('+', '-')
            .Replace('/', '_');

    public static byte[] Base64UrlDecode(string value)
    {
        if (string.IsNullOrEmpty(value))
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Empty base64url token segment.");
        }

        var padded = value.Replace('-', '+').Replace('_', '/');
        var mod = padded.Length % 4;
        if (mod == 1)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Malformed base64url token segment.");
        }

        if (mod > 0)
        {
            padded += new string('=', 4 - mod);
        }

        try
        {
            return Convert.FromBase64String(padded);
        }
        catch (FormatException ex)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Malformed base64url token segment.", ex);
        }
    }

    public static string GenerateRandomToken(int byteCount = 32)
    {
        Span<byte> buffer = stackalloc byte[byteCount];
        RandomNumberGenerator.Fill(buffer);
        return Base64UrlEncode(buffer);
    }

    public static string ComputeS256Challenge(string verifier)
    {
        if (string.IsNullOrEmpty(verifier))
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "PKCE code verifier must not be empty.");
        }

        Span<byte> digest = stackalloc byte[32];
        SHA256.HashData(Encoding.UTF8.GetBytes(verifier), digest);
        return Base64UrlEncode(digest);
    }

    public static async Task<string> ValidateIdTokenAsync(
        string idToken,
        string clientId,
        string nonce,
        HttpClient httpClient,
        DateTimeOffset? now = null,
        CancellationToken ct = default)
    {
        var parts = idToken.Split('.');
        if (parts.Length != 3)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Malformed JWT ID token.");
        }

        string? kid;
        try
        {
            using var headerDoc = JsonDocument.Parse(Base64UrlDecode(parts[0]));
            var alg = headerDoc.RootElement.TryGetProperty("alg", out var algProp) ? algProp.GetString() : null;
            kid = headerDoc.RootElement.TryGetProperty("kid", out var kidProp) ? kidProp.GetString() : null;
            if (alg != "RS256" || string.IsNullOrEmpty(kid))
            {
                throw new EngineException(EngineErrorKind.Unauthorized, "Unsupported ID token signature algorithm.");
            }
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Malformed JWT header.", ex);
        }

        using var jwksResp = await httpClient.GetAsync(ChatGptClientConfig.JwksEndpoint, ct).ConfigureAwait(false);
        SafeHttp.ValidateStandardStatus((int)jwksResp.StatusCode);
        var jwksBytes = await jwksResp.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);

        byte[] modulus;
        byte[] exponent;
        try
        {
            using var jwksDoc = JsonDocument.Parse(jwksBytes);
            if (!jwksDoc.RootElement.TryGetProperty("keys", out var keysArr) || keysArr.ValueKind != JsonValueKind.Array)
            {
                throw new EngineException(EngineErrorKind.Unauthorized, "Invalid JWKS document.");
            }

            JsonElement? matchedKey = null;
            foreach (var k in keysArr.EnumerateArray())
            {
                if (k.ValueKind == JsonValueKind.Object &&
                    k.TryGetProperty("kid", out var kId) && kId.GetString() == kid &&
                    k.TryGetProperty("kty", out var kty) && kty.GetString() == "RSA")
                {
                    matchedKey = k;
                    break;
                }
            }

            if (matchedKey is not { } jwk ||
                !jwk.TryGetProperty("n", out var nProp) || nProp.GetString() is not { } nStr ||
                !jwk.TryGetProperty("e", out var eProp) || eProp.GetString() is not { } eStr)
            {
                throw new EngineException(EngineErrorKind.Unauthorized, "Matching signing key not found in JWKS.");
            }

            modulus = Base64UrlDecode(nStr);
            exponent = Base64UrlDecode(eStr);
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Invalid JWKS JSON.", ex);
        }

        using var rsa = RSA.Create();
        rsa.ImportParameters(new RSAParameters
        {
            Modulus = modulus,
            Exponent = exponent,
        });

        var signedBytes = Encoding.UTF8.GetBytes($"{parts[0]}.{parts[1]}");
        var signature = Base64UrlDecode(parts[2]);
        if (!rsa.VerifyData(signedBytes, signature, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1))
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "JWT signature verification failed.");
        }

        try
        {
            using var claimsDoc = JsonDocument.Parse(Base64UrlDecode(parts[1]));
            return ValidateClaims(claimsDoc.RootElement, clientId, nonce, now ?? DateTimeOffset.UtcNow);
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Malformed JWT claims.", ex);
        }
    }

    public static string ValidateClaims(JsonElement claims, string clientId, string nonce, DateTimeOffset now)
    {
        var nowUnix = now.ToUnixTimeSeconds() + (now.Millisecond / 1000.0);

        var iss = claims.TryGetProperty("iss", out var issProp) && issProp.ValueKind == JsonValueKind.String
            ? issProp.GetString()
            : null;
        if (iss != "https://auth.openai.com")
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Unexpected ID token issuer.");
        }

        var audiences = new List<string>();
        if (claims.TryGetProperty("aud", out var audProp))
        {
            if (audProp.ValueKind == JsonValueKind.String && audProp.GetString() is { } singleAud)
            {
                audiences.Add(singleAud);
            }
            else if (audProp.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in audProp.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String && item.GetString() is { } a)
                    {
                        audiences.Add(a);
                    }
                }
            }
        }

        if (!audiences.Contains(clientId, StringComparer.Ordinal))
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "ID token audience mismatch.");
        }

        if (audiences.Count > 1)
        {
            var azp = claims.TryGetProperty("azp", out var azpProp) && azpProp.ValueKind == JsonValueKind.String
                ? azpProp.GetString()
                : null;
            if (azp != clientId)
            {
                throw new EngineException(EngineErrorKind.Unauthorized, "ID token authorized party mismatch.");
            }
        }

        if (!claims.TryGetProperty("exp", out var expProp) || !expProp.TryGetDouble(out var exp) || exp <= nowUnix)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "ID token has expired.");
        }

        if (!claims.TryGetProperty("iat", out var iatProp) || !iatProp.TryGetDouble(out var iat) || iat > nowUnix + 5)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "ID token issued-at timestamp is invalid.");
        }

        if (claims.TryGetProperty("nbf", out var nbfProp) && nbfProp.TryGetDouble(out var nbf) && nbf > nowUnix + 5)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "ID token is not yet valid.");
        }

        var tokenNonce = claims.TryGetProperty("nonce", out var nonceProp) && nonceProp.ValueKind == JsonValueKind.String
            ? nonceProp.GetString()
            : null;
        if (tokenNonce != nonce)
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "ID token nonce mismatch.");
        }

        var sub = claims.TryGetProperty("sub", out var subProp) && subProp.ValueKind == JsonValueKind.String
            ? subProp.GetString()
            : null;
        if (string.IsNullOrEmpty(sub))
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "ID token subject is missing.");
        }

        return sub;
    }
}

public interface IChatGptBrowserAuthorizer
{
    Task<(Uri CallbackUrl, string RedirectUri)> AuthorizeAsync(
        IReadOnlyDictionary<string, string> parameters,
        CancellationToken ct = default);
}

public sealed class LoopbackChatGptAuthorizer : IChatGptBrowserAuthorizer
{
    private readonly Action<Uri>? _openBrowserOverride;
    private readonly TimeSpan _connectionReadTimeout;

    public LoopbackChatGptAuthorizer(Action<Uri>? openBrowserOverride = null, TimeSpan? connectionReadTimeout = null)
    {
        _openBrowserOverride = openBrowserOverride;
        _connectionReadTimeout = connectionReadTimeout ?? TimeSpan.FromSeconds(3);
    }

    public async Task<(Uri CallbackUrl, string RedirectUri)> AuthorizeAsync(
        IReadOnlyDictionary<string, string> parameters,
        CancellationToken ct = default)
    {
        using var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        var port = ((IPEndPoint)listener.LocalEndpoint).Port;
        var redirectUri = $"http://127.0.0.1:{port}/auth/callback";

        var allParams = new SortedDictionary<string, string>(StringComparer.Ordinal);
        foreach (var (k, v) in parameters)
        {
            allParams[k] = v;
        }
        allParams["redirect_uri"] = redirectUri;

        var queryString = string.Join("&", allParams.Select(kv =>
            $"{Uri.EscapeDataString(kv.Key)}={Uri.EscapeDataString(kv.Value)}"));
        var authorizeUrl = new Uri($"{ChatGptClientConfig.AuthorizeEndpoint}?{queryString}");

        try
        {
            if (_openBrowserOverride is not null)
            {
                _openBrowserOverride(authorizeUrl);
            }
            else
            {
                Process.Start(new ProcessStartInfo
                {
                    FileName = authorizeUrl.AbsoluteUri,
                    UseShellExecute = true,
                });
            }
        }
        catch (Exception ex)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "Open your default browser to sign in.", ex);
        }

        var expectedState = allParams.GetValueOrDefault("state") ?? string.Empty;
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeoutCts.CancelAfter(TimeSpan.FromSeconds(180));

        try
        {
            while (!timeoutCts.IsCancellationRequested)
            {
                TcpClient client;
                try
                {
                    client = await listener.AcceptTcpClientAsync(timeoutCts.Token).ConfigureAwait(false);
                }
                catch (SocketException ex) when (!timeoutCts.IsCancellationRequested && IsTransientAcceptError(ex.SocketErrorCode))
                {
                    await Task.Delay(20, timeoutCts.Token).ConfigureAwait(false);
                    continue;
                }

                using (client)
                {
                    // WHY: ReceiveTimeout does not apply to async ReadAsync; bound each connection so idle preconnects cannot stall sign-in.
                    using var connCts = CancellationTokenSource.CreateLinkedTokenSource(timeoutCts.Token);
                    connCts.CancelAfter(_connectionReadTimeout);
                    try
                    {
                        await using var stream = client.GetStream();

                        var buffer = new byte[8192];
                        var total = 0;
                        while (total < buffer.Length)
                        {
                            var read = await stream.ReadAsync(buffer.AsMemory(total, buffer.Length - total), connCts.Token).ConfigureAwait(false);
                            if (read <= 0) break;
                            total += read;
                            if (Array.IndexOf(buffer, (byte)'\n', 0, total) >= 0) break;
                        }

                        if (total == 0)
                        {
                            continue;
                        }

                        var requestText = Encoding.UTF8.GetString(buffer, 0, total);
                        var firstLineEnd = requestText.IndexOf("\r\n", StringComparison.Ordinal);
                        var firstLine = firstLineEnd >= 0 ? requestText[..firstLineEnd] : requestText.Split('\n')[0];
                        var tokens = firstLine.Split(' ', StringSplitOptions.RemoveEmptyEntries);

                        if (tokens.Length == 3 &&
                            tokens[0] == "GET" &&
                            tokens[1].StartsWith("/auth/callback?", StringComparison.Ordinal) &&
                            Uri.TryCreate($"http://127.0.0.1:{port}{tokens[1]}", UriKind.Absolute, out var callbackUri) &&
                            ParseQueryDictionary(callbackUri, allowDuplicates: true).GetValueOrDefault("state") == expectedState)
                        {
                            try
                            {
                                const string body = "Sign-in received. You can return to Keyling.";
                                var okHeader = $"HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: {Encoding.UTF8.GetByteCount(body)}\r\nConnection: close\r\n\r\n{body}";
                                await stream.WriteAsync(Encoding.UTF8.GetBytes(okHeader), connCts.Token).ConfigureAwait(false);
                            }
                            catch (Exception ex) when (ex is IOException or SocketException or ObjectDisposedException or OperationCanceledException)
                            {
                            }

                            return (callbackUri, redirectUri);
                        }

                        const string badResponse = "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                        await stream.WriteAsync(Encoding.UTF8.GetBytes(badResponse), connCts.Token).ConfigureAwait(false);
                    }
                    catch (OperationCanceledException) when (!timeoutCts.IsCancellationRequested)
                    {
                        continue;
                    }
                    catch (Exception ex) when (ex is IOException or SocketException or ObjectDisposedException or UriFormatException)
                    {
                        continue;
                    }
                }
            }
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new EngineException(EngineErrorKind.Timeout, "Timed out waiting for ChatGPT browser sign-in.");
        }
        finally
        {
            listener.Stop();
        }

        throw new EngineException(EngineErrorKind.Timeout, "Timed out waiting for ChatGPT browser sign-in.");
    }

    private static bool IsTransientAcceptError(SocketError error) => error is
        SocketError.ConnectionReset or
        SocketError.ConnectionAborted or
        SocketError.Interrupted or
        SocketError.WouldBlock or
        SocketError.TryAgain;

    public static Dictionary<string, string> ParseQueryDictionary(Uri uri, bool allowDuplicates = false)
    {
        var result = new Dictionary<string, string>(StringComparer.Ordinal);
        var query = uri.Query;
        if (string.IsNullOrEmpty(query))
        {
            return result;
        }

        var trimmed = query.TrimStart('?');
        foreach (var pair in trimmed.Split('&', StringSplitOptions.RemoveEmptyEntries))
        {
            var eq = pair.IndexOf('=');
            var rawKey = eq >= 0 ? pair[..eq] : pair;
            var rawVal = eq >= 0 ? pair[(eq + 1)..] : string.Empty;
            var key = Uri.UnescapeDataString(rawKey.Replace('+', ' '));
            var val = Uri.UnescapeDataString(rawVal.Replace('+', ' '));
            if (!allowDuplicates && result.ContainsKey(key))
            {
                throw new EngineException(EngineErrorKind.Unauthorized, "Duplicate OAuth callback parameter.");
            }
            result[key] = val;
        }

        return result;
    }
}

public sealed class ChatGptTokens
{
    [JsonPropertyName("accessToken")]
    public string AccessToken { get; set; } = string.Empty;

    [JsonPropertyName("refreshToken")]
    public string RefreshToken { get; set; } = string.Empty;

    [JsonPropertyName("idToken")]
    public string IdToken { get; set; } = string.Empty;

    [JsonPropertyName("expiresAt")]
    public DateTimeOffset ExpiresAt { get; set; }

    [JsonPropertyName("scopes")]
    public List<string> Scopes { get; set; } = [];

    [JsonPropertyName("earliestRefreshAt")]
    public DateTimeOffset? EarliestRefreshAt { get; set; }

    public bool HasRequiredPlanScopes =>
        !string.IsNullOrEmpty(AccessToken) &&
        Scopes.Contains("chatgpt.tokens.use.direct", StringComparer.Ordinal) &&
        Scopes.Contains("resource.invoke", StringComparer.Ordinal);

    public bool NeedsRefresh(DateTimeOffset now) => (ExpiresAt - now).TotalSeconds <= 60;
}

public sealed class ChatGptRegistration
{
    [JsonPropertyName("clientID")]
    public string ClientId { get; set; } = string.Empty;

    [JsonPropertyName("subject")]
    public string Subject { get; set; } = string.Empty;

    [JsonPropertyName("tokens")]
    public ChatGptTokens? Tokens { get; set; }
}

public sealed class ChatGptVault
{
    [JsonPropertyName("hostID")]
    public string HostId { get; set; } = $"urn:uuid:{Guid.NewGuid():D}";

    [JsonPropertyName("registrations")]
    public List<ChatGptRegistration> Registrations { get; set; } = [];

    [JsonPropertyName("active")]
    public int? Active { get; set; }
}

public sealed class ChatGptAccountService : IChatGptAccount
{
    private static readonly HashSet<string> UnusableRefreshCodes = new(StringComparer.OrdinalIgnoreCase)
    {
        "invalid_grant",
        "invalid_refresh_token",
        "token_expired",
        "refresh_token_expired",
        "refresh_token_invalidated",
        "refresh_token_reused",
    };

    private sealed class UnusableRefreshException : Exception;

    private readonly SemaphoreSlim _mutex = new(1, 1);
    private readonly ISecretStore _secrets;
    private readonly HttpClient _httpClient;
    private readonly IChatGptBrowserAuthorizer _browser;

    private int _generation;
    private int _catalogVersion;
    private (int Version, byte[] Data)? _cachedCatalog;
    private Task<ChatGptTokens>? _inFlightRefresh;
    private bool _signingIn;
    private bool _signingOut;

    public event Action? AuthStateChanged;

    public ChatGptAccountService(
        ISecretStore secrets,
        HttpClient? httpClient = null,
        IChatGptBrowserAuthorizer? browser = null)
    {
        _secrets = secrets ?? throw new ArgumentNullException(nameof(secrets));
        _httpClient = httpClient ?? SafeHttp.CreateClient();
        _browser = browser ?? new LoopbackChatGptAuthorizer();
    }

    public bool IsSignedIn
    {
        get
        {
            try
            {
                return CheckSignedInCore();
            }
            catch
            {
                return false;
            }
        }
    }

    public Task<bool> IsSignedInAsync(CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        return Task.FromResult(CheckSignedInCore());
    }

    private bool CheckSignedInCore()
    {
        if (_signingOut)
        {
            return false;
        }

        try
        {
            var vault = LoadVaultRaw();
            if (vault.Active is not { } index || index < 0 || index >= vault.Registrations.Count)
            {
                return false;
            }

            return vault.Registrations[index].Tokens?.HasRequiredPlanScopes == true;
        }
        catch (CorruptVaultException)
        {
            return false;
        }
    }

    public async Task SignInAsync(CancellationToken ct = default)
    {
        ChatGptVault vault;
        int startGen;
        ChatGptRegistration? selected;

        await _mutex.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (_signingIn || _signingOut)
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "ChatGPT sign-in is already in progress.");
            }

            // WHY: Load and persist before setting _signingIn so a DPAPI I/O failure cannot wedge future sign-ins.
            vault = LoadVaultOrReset();
            SaveVault(vault);
            startGen = _generation;
            selected = vault.Active is { } idx && idx >= 0 && idx < vault.Registrations.Count
                ? vault.Registrations[idx]
                : null;
            _signingIn = true;
        }
        finally
        {
            _mutex.Release();
        }

        try
        {
            var state = OAuthPkce.GenerateRandomToken();
            var nonce = OAuthPkce.GenerateRandomToken();
            var verifier = OAuthPkce.GenerateRandomToken();
            var challenge = OAuthPkce.ComputeS256Challenge(verifier);

            var parameters = new Dictionary<string, string>(StringComparer.Ordinal)
            {
                ["client_id"] = selected?.ClientId ?? ChatGptClientConfig.RegistrationClientId,
                ["ext_agent_host_id"] = vault.HostId,
                ["response_type"] = "code",
                ["scope"] = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                ["resource"] = ChatGptClientConfig.Resource,
                ["state"] = state,
                ["nonce"] = nonce,
                ["code_challenge_method"] = "S256",
                ["code_challenge"] = challenge,
            };

            if (selected is not null)
            {
                if (!string.IsNullOrEmpty(selected.Tokens?.IdToken))
                {
                    parameters["id_token_hint"] = selected.Tokens.IdToken;
                }
            }
            else
            {
                parameters["agent_name_hint"] = "Keyling";
            }

            var (callbackUrl, redirectUri) = await _browser.AuthorizeAsync(parameters, ct).ConfigureAwait(false);
            var (code, clientId) = ValidateCallback(callbackUrl, state, selected?.ClientId);

            var reply = await RequestTokensAsync(
                new Dictionary<string, string>
                {
                    ["grant_type"] = "authorization_code",
                    ["client_id"] = clientId,
                    ["code"] = code,
                    ["code_verifier"] = verifier,
                    ["redirect_uri"] = redirectUri,
                    ["resource"] = ChatGptClientConfig.Resource,
                },
                _httpClient,
                previous: null,
                ct).ConfigureAwait(false);

            try
            {
                ct.ThrowIfCancellationRequested();
                var subject = await OAuthPkce.ValidateIdTokenAsync(reply.IdToken, clientId, nonce, _httpClient, ct: ct).ConfigureAwait(false);
                if (selected is not null && !string.Equals(selected.Subject, subject, StringComparison.Ordinal))
                {
                    throw new EngineException(EngineErrorKind.Unauthorized, "Signed-in account did not match the existing registration.");
                }

                await _mutex.WaitAsync(CancellationToken.None).ConfigureAwait(false);
                try
                {
                    ct.ThrowIfCancellationRequested();
                    if (_generation != startGen || _signingOut)
                    {
                        throw new OperationCanceledException();
                    }

                    var registration = new ChatGptRegistration
                    {
                        ClientId = clientId,
                        Subject = subject,
                        Tokens = reply,
                    };

                    if (vault.Active is { } activeIdx && activeIdx >= 0 && activeIdx < vault.Registrations.Count)
                    {
                        vault.Registrations[activeIdx] = registration;
                    }
                    else
                    {
                        vault.Registrations.Add(registration);
                        vault.Active = vault.Registrations.Count - 1;
                    }

                    SaveVault(vault);
                    _generation++;
                    InvalidateCatalogCore();
                    _inFlightRefresh = null;
                }
                finally
                {
                    _mutex.Release();
                }

                AuthStateChanged?.Invoke();
            }
            catch
            {
                // WHY: Cancellation can arrive after the server has already issued a grant.
                try
                {
                    await RevokeRemoteAsync(reply, clientId, _httpClient, CancellationToken.None).ConfigureAwait(false);
                }
                catch
                {
                }

                throw;
            }
        }
        finally
        {
            await _mutex.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            _signingIn = false;
            _mutex.Release();
        }
    }

    public async Task SignOutAsync(CancellationToken ct = default)
    {
        Task<ChatGptTokens>? pendingRefresh;
        await _mutex.WaitAsync(ct).ConfigureAwait(false);
        if (_signingOut)
        {
            _mutex.Release();
            return;
        }
        _signingOut = true;
        pendingRefresh = _inFlightRefresh;
        _mutex.Release();

        try
        {
            if (pendingRefresh is not null)
            {
                try
                {
                    await pendingRefresh.ConfigureAwait(false);
                }
                catch
                {
                }
            }

            ChatGptRegistration? toRevoke = null;
            await _mutex.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            try
            {
                _generation++;
                InvalidateCatalogCore();
                _inFlightRefresh = null;
                ChatGptVault? vault = null;
                try
                {
                    vault = LoadVaultRaw();
                }
                catch (CorruptVaultException)
                {
                    // WHY: Clear malformed or legacy placeholder OAuth data without deleting secrets on transient DPAPI read errors.
                    _secrets.DeleteSecret(SecretKeys.ChatGptOAuth);
                }

                if (vault is not null && vault.Active is { } idx && idx >= 0 && idx < vault.Registrations.Count)
                {
                    var current = vault.Registrations[idx];
                    toRevoke = new ChatGptRegistration
                    {
                        ClientId = current.ClientId,
                        Subject = current.Subject,
                        Tokens = current.Tokens,
                    };
                    vault.Registrations[idx].Tokens = null;
                    SaveVault(vault);
                }
            }
            finally
            {
                _mutex.Release();
            }

            // WHY: Retire translation caches as soon as local credentials are cleared, before awaiting remote revocation.
            AuthStateChanged?.Invoke();

            if (toRevoke?.Tokens is { } tokens)
            {
                // WHY: Complete remote revocation on a bounded independent timeout even if the Settings window closes.
                using var revokeCts = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                try
                {
                    await RevokeRemoteAsync(tokens, toRevoke.ClientId, _httpClient, revokeCts.Token).ConfigureAwait(false);
                }
                catch (Exception ex)
                {
                    throw new EngineException(
                        EngineErrorKind.Network,
                        "Signed out locally. Remote revocation was not confirmed. Disconnect Keyling in ChatGPT Settings. Older sign-ins may be listed as Glossa.",
                        ex);
                }
            }
        }
        finally
        {
            await _mutex.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            _signingOut = false;
            _mutex.Release();
        }
    }

    public async Task<string> GetAccessTokenAsync(CancellationToken ct = default)
    {
        Task<ChatGptTokens> refreshTask;
        int startGen;

        await _mutex.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (_signingOut)
            {
                throw new OperationCanceledException(ct);
            }

            var vault = LoadVault();
            if (vault.Active is not { } index ||
                index < 0 ||
                index >= vault.Registrations.Count ||
                vault.Registrations[index].Tokens is not { } tokens)
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Sign in with ChatGPT.");
            }

            if (!tokens.HasRequiredPlanScopes)
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Sign in and authorize ChatGPT plan usage.");
            }

            var now = DateTimeOffset.UtcNow;
            if (!tokens.NeedsRefresh(now))
            {
                return tokens.AccessToken;
            }

            if (tokens.EarliestRefreshAt is { } earliest && earliest > now && tokens.ExpiresAt > now)
            {
                return tokens.AccessToken;
            }

            startGen = _generation;
            if (_inFlightRefresh is not null)
            {
                refreshTask = _inFlightRefresh;
            }
            else
            {
                var registration = vault.Registrations[index];
                refreshTask = RefreshCoreAsync(index, registration.ClientId, tokens, startGen);
                _inFlightRefresh = refreshTask;
            }
        }
        finally
        {
            _mutex.Release();
        }

        var updated = await refreshTask.WaitAsync(ct).ConfigureAwait(false);
        if (_generation != startGen)
        {
            throw new OperationCanceledException(ct);
        }

        return updated.AccessToken;
    }

    private async Task<ChatGptTokens> RefreshCoreAsync(
        int activeIndex,
        string clientId,
        ChatGptTokens previousTokens,
        int expectedGeneration)
    {
        try
        {
            ChatGptTokens updated;
            try
            {
                updated = await RequestTokensAsync(
                    new Dictionary<string, string>
                    {
                        ["grant_type"] = "refresh_token",
                        ["client_id"] = clientId,
                        ["refresh_token"] = previousTokens.RefreshToken,
                        ["resource"] = ChatGptClientConfig.Resource,
                    },
                    _httpClient,
                    previousTokens,
                    CancellationToken.None).ConfigureAwait(false);
            }
            catch (UnusableRefreshException)
            {
                await _mutex.WaitAsync(CancellationToken.None).ConfigureAwait(false);
                var cleared = false;
                try
                {
                    if (_generation == expectedGeneration)
                    {
                        var latest = LoadVault();
                        if (activeIndex < latest.Registrations.Count)
                        {
                            latest.Registrations[activeIndex].Tokens = null;
                            SaveVault(latest);
                            cleared = true;
                        }
                    }
                }
                finally
                {
                    _mutex.Release();
                }

                if (cleared)
                {
                    AuthStateChanged?.Invoke();
                }

                throw new EngineException(EngineErrorKind.Unauthorized, "ChatGPT session expired. Sign in again.");
            }

            await _mutex.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            try
            {
                if (_generation != expectedGeneration)
                {
                    throw new OperationCanceledException();
                }

                var latest = LoadVault();
                if (latest.Active != activeIndex ||
                    activeIndex >= latest.Registrations.Count ||
                    latest.Registrations[activeIndex].ClientId != clientId)
                {
                    throw new OperationCanceledException();
                }

                latest.Registrations[activeIndex].Tokens = updated;
                SaveVault(latest);
                return updated;
            }
            finally
            {
                _mutex.Release();
            }
        }
        finally
        {
            await _mutex.WaitAsync(CancellationToken.None).ConfigureAwait(false);
            _inFlightRefresh = null;
            _mutex.Release();
        }
    }

    public async Task<byte[]> GetModelCatalogAsync(string token, HttpClient? clientOverride = null, CancellationToken ct = default)
    {
        int version;
        await _mutex.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (_signingOut)
            {
                throw new OperationCanceledException(ct);
            }

            var vault = LoadVault();
            if (vault.Active is not { } idx ||
                idx < 0 ||
                idx >= vault.Registrations.Count ||
                vault.Registrations[idx].Tokens?.AccessToken != token)
            {
                throw new OperationCanceledException(ct);
            }

            version = _catalogVersion;
            if (_cachedCatalog is { } cached && cached.Version == version)
            {
                return cached.Data;
            }
        }
        finally
        {
            _mutex.Release();
        }

        var client = clientOverride ?? _httpClient;
        using var req = new HttpRequestMessage(HttpMethod.Get, ChatGptClientConfig.ModelsEndpoint);
        req.Headers.Authorization = new System.Net.Http.Headers.AuthenticationHeaderValue("Bearer", token);
        using var resp = await client.SendAsync(req, ct).ConfigureAwait(false);
        SafeHttp.ValidateStandardStatus((int)resp.StatusCode);
        var data = await resp.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);

        await _mutex.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            if (_catalogVersion == version && !_signingOut)
            {
                _cachedCatalog = (version, data);
            }
        }
        finally
        {
            _mutex.Release();
        }

        return data;
    }

    public async Task InvalidateCatalogAsync()
    {
        await _mutex.WaitAsync().ConfigureAwait(false);
        try
        {
            InvalidateCatalogCore();
        }
        finally
        {
            _mutex.Release();
        }
    }

    private void InvalidateCatalogCore()
    {
        _catalogVersion++;
        _cachedCatalog = null;
    }

    public static (string Code, string ClientId) ValidateCallback(Uri callbackUrl, string expectedState, string? existingClientId)
    {
        var query = LoopbackChatGptAuthorizer.ParseQueryDictionary(callbackUrl, allowDuplicates: false);
        if (!query.TryGetValue("state", out var state) || state != expectedState ||
            query.ContainsKey("error") ||
            !query.TryGetValue("code", out var code) || string.IsNullOrEmpty(code))
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "ChatGPT authorization callback validation failed.");
        }

        var clientId = query.GetValueOrDefault("client_id") ?? existingClientId ?? string.Empty;
        if (string.IsNullOrEmpty(clientId) ||
            clientId == ChatGptClientConfig.RegistrationClientId ||
            (existingClientId is not null && clientId != existingClientId))
        {
            throw new EngineException(EngineErrorKind.Unauthorized, "Invalid ChatGPT OAuth client registration.");
        }

        return (code, clientId);
    }

    public static HttpRequestMessage CreateFormRequest(Uri url, IReadOnlyDictionary<string, string> values)
    {
        var encoded = string.Join("&", values
            .OrderBy(kv => kv.Key, StringComparer.Ordinal)
            .Select(kv => $"{Uri.EscapeDataString(kv.Key)}={Uri.EscapeDataString(kv.Value)}"));

        return new HttpRequestMessage(HttpMethod.Post, url)
        {
            Content = new StringContent(encoded, Encoding.UTF8, "application/x-www-form-urlencoded"),
        };
    }

    public static async Task<ChatGptTokens> RequestTokensAsync(
        IReadOnlyDictionary<string, string> values,
        HttpClient httpClient,
        ChatGptTokens? previous = null,
        CancellationToken ct = default)
    {
        using var request = CreateFormRequest(new Uri(ChatGptClientConfig.TokenEndpoint), values);
        using var response = await httpClient.SendAsync(request, ct).ConfigureAwait(false);
        var status = (int)response.StatusCode;
        var bytes = await response.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);

        if (status is < 200 or >= 300)
        {
            if (values.GetValueOrDefault("grant_type") == "refresh_token" && bytes.Length > 0)
            {
                try
                {
                    using var errDoc = JsonDocument.Parse(bytes);
                    string? code = null;
                    if (errDoc.RootElement.TryGetProperty("error", out var errProp))
                    {
                        if (errProp.ValueKind == JsonValueKind.String)
                        {
                            code = errProp.GetString();
                        }
                        else if (errProp.ValueKind == JsonValueKind.Object &&
                                 errProp.TryGetProperty("code", out var nestedCode) &&
                                 nestedCode.ValueKind == JsonValueKind.String)
                        {
                            code = nestedCode.GetString();
                        }
                    }

                    if (code is not null && UnusableRefreshCodes.Contains(code))
                    {
                        throw new UnusableRefreshException();
                    }
                }
                catch (JsonException)
                {
                }
            }

            SafeHttp.ValidateStandardStatus(status);
        }

        try
        {
            using var doc = JsonDocument.Parse(bytes);
            var root = doc.RootElement;
            var access = root.TryGetProperty("access_token", out var aProp) && aProp.ValueKind == JsonValueKind.String
                ? aProp.GetString()
                : null;
            var rawRefresh = root.TryGetProperty("refresh_token", out var rProp) && rProp.ValueKind == JsonValueKind.String
                ? rProp.GetString()
                : null;
            var refresh = !string.IsNullOrEmpty(rawRefresh) ? rawRefresh : previous?.RefreshToken;
            var expiresSec = root.TryGetProperty("expires_in", out var expProp) && expProp.TryGetDouble(out var expVal)
                ? expVal
                : 0.0;

            var idToken = (root.TryGetProperty("id_token", out var idProp) && idProp.ValueKind == JsonValueKind.String
                ? idProp.GetString()
                : null) ?? previous?.IdToken;
            var tokenType = root.TryGetProperty("token_type", out var ttProp) && ttProp.ValueKind == JsonValueKind.String
                ? ttProp.GetString()
                : null;

            if (string.IsNullOrEmpty(access) ||
                string.IsNullOrEmpty(refresh) ||
                expiresSec <= 0 ||
                string.IsNullOrEmpty(idToken) ||
                !string.Equals(tokenType, "bearer", StringComparison.OrdinalIgnoreCase))
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Invalid OAuth token response.");
            }

            List<string> scopes;
            if (root.TryGetProperty("scope", out var scopeProp) && scopeProp.ValueKind == JsonValueKind.String && scopeProp.GetString() is { } scopeStr)
            {
                scopes = scopeStr.Split(' ', StringSplitOptions.RemoveEmptyEntries).ToList();
            }
            else
            {
                scopes = previous?.Scopes.ToList() ?? [];
            }

            if (!scopes.Contains("chatgpt.tokens.use.direct", StringComparer.Ordinal) ||
                !scopes.Contains("resource.invoke", StringComparer.Ordinal))
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "Authorize ChatGPT plan usage during sign-in.");
            }

            DateTimeOffset? earliestRefresh = null;
            if (root.TryGetProperty("earliest_refresh_at", out var erProp) && erProp.TryGetDouble(out var erUnix))
            {
                earliestRefresh = DateTimeOffset.FromUnixTimeMilliseconds((long)(erUnix * 1000));
            }

            return new ChatGptTokens
            {
                AccessToken = access,
                RefreshToken = refresh,
                IdToken = idToken,
                ExpiresAt = DateTimeOffset.UtcNow.AddSeconds(expiresSec),
                Scopes = scopes,
                EarliestRefreshAt = earliestRefresh,
            };
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Invalid OAuth token response JSON.", ex);
        }
    }

    private static async Task RevokeRemoteAsync(ChatGptTokens tokens, string clientId, HttpClient httpClient, CancellationToken ct)
    {
        using var discResp = await httpClient.GetAsync(ChatGptClientConfig.OpenIdConfigEndpoint, ct).ConfigureAwait(false);
        SafeHttp.ValidateStandardStatus((int)discResp.StatusCode);
        var discBytes = await discResp.Content.ReadAsByteArrayAsync(ct).ConfigureAwait(false);

        Uri? revokeUri = null;
        using (var doc = JsonDocument.Parse(discBytes))
        {
            if (doc.RootElement.TryGetProperty("revocation_endpoint", out var revProp) &&
                revProp.ValueKind == JsonValueKind.String &&
                Uri.TryCreate(revProp.GetString(), UriKind.Absolute, out var parsed) &&
                parsed.Scheme == "https" &&
                parsed.DnsSafeHost == "auth.openai.com")
            {
                revokeUri = parsed;
            }
        }

        if (revokeUri is null)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Invalid revocation endpoint.");
        }

        using var revReq = CreateFormRequest(revokeUri, new Dictionary<string, string>
        {
            ["token"] = tokens.RefreshToken,
            ["token_type_hint"] = "refresh_token",
            ["client_id"] = clientId,
        });
        using var revResp = await httpClient.SendAsync(revReq, ct).ConfigureAwait(false);
        SafeHttp.ValidateStandardStatus((int)revResp.StatusCode);
    }

    private sealed class CorruptVaultException(string message, Exception? inner = null)
        : Exception(message, inner);

    private ChatGptVault LoadVaultOrReset()
    {
        try
        {
            return LoadVaultRaw();
        }
        catch (CorruptVaultException)
        {
            // WHY: Replace corrupt or legacy placeholder OAuth entries while preserving secrets on DPAPI read failures.
            return new ChatGptVault();
        }
    }

    private ChatGptVault LoadVault()
    {
        try
        {
            return LoadVaultRaw();
        }
        catch (CorruptVaultException ex)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, ex.Message, ex.InnerException);
        }
    }

    private ChatGptVault LoadVaultRaw()
    {
        var json = _secrets.GetSecret(SecretKeys.ChatGptOAuth);
        if (string.IsNullOrWhiteSpace(json))
        {
            return new ChatGptVault();
        }

        ChatGptVault? vault;
        try
        {
            vault = JsonSerializer.Deserialize<ChatGptVault>(json);
        }
        catch (JsonException ex)
        {
            throw new CorruptVaultException("Your ChatGPT sign-in is no longer valid. Sign in again.", ex);
        }

        if (vault is null)
        {
            return new ChatGptVault();
        }

        if (vault.Active is { } active && (active < 0 || active >= vault.Registrations.Count))
        {
            throw new CorruptVaultException("Your saved ChatGPT account is no longer valid. Sign in again.");
        }

        return vault;
    }

    private void SaveVault(ChatGptVault vault)
    {
        var json = JsonSerializer.Serialize(vault);
        _secrets.SetSecret(SecretKeys.ChatGptOAuth, json);
    }
}

public sealed class ChatGptEngine : IImageTranslationEngine, IParagraphBatchEngine
{
    private static readonly string[] PreferredDefaultModels =
    [
        "gpt-6-luna",
        "gpt-6.1-sol",
        "gpt-6.2-sol",
        "gpt-6-astra",
        "gpt-6.3-astra",
    ];

    private readonly ChatGptAccountService _account;
    private readonly string _preferredModel;
    private readonly HttpClient _httpClient;

    public EngineKind Kind => EngineKind.ChatGpt;
    public string DisplayName => "ChatGPT";
    public bool IsConfigured => _account.IsSignedIn;
    public bool SupportsImageInput => true;

    public ChatGptEngine(ChatGptAccountService account, string preferredModel = "", HttpClient? httpClient = null)
    {
        _account = account ?? throw new ArgumentNullException(nameof(account));
        _preferredModel = preferredModel?.Trim() ?? string.Empty;
        _httpClient = httpClient ?? SafeHttp.CreateClient();
    }

    public async IAsyncEnumerable<string> TranslateAsync(
        TranslationRequest request,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        var token = await _account.GetAccessTokenAsync(ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        var catalogBytes = await _account.GetModelCatalogAsync(token, _httpClient, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();

        string chosenModel;
        try
        {
            chosenModel = SelectModel(catalogBytes, _preferredModel);
        }
        catch
        {
            await _account.InvalidateCatalogAsync().ConfigureAwait(false);
            throw;
        }

        var body = new JsonObject
        {
            ["model"] = chosenModel,
            ["stream"] = true,
            ["store"] = false,
            ["instructions"] = SafeHttp.BuildInstructions(request),
            ["input"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "user",
                    ["content"] = request.Text,
                },
            },
        };

        if (!chosenModel.Contains("-pro", StringComparison.OrdinalIgnoreCase))
        {
            if (chosenModel.StartsWith("gpt-6", StringComparison.OrdinalIgnoreCase) ||
                chosenModel.StartsWith("gpt-5.", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning"] = new JsonObject { ["effort"] = "none" };
            }
            else if (chosenModel.StartsWith("gpt-5", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning"] = new JsonObject { ["effort"] = "minimal" };
            }
        }

        using var httpRequest = SafeHttp.CreateJsonPost(new Uri(ChatGptClientConfig.ResponsesEndpoint), body.ToJsonString(), token);

        IAsyncEnumerator<string>? enumerator = null;
        try
        {
            enumerator = SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Responses, ct).GetAsyncEnumerator(ct);
            while (true)
            {
                bool hasNext;
                try
                {
                    hasNext = await enumerator.MoveNextAsync().ConfigureAwait(false);
                }
                catch (Exception ex)
                {
                    if (!ct.IsCancellationRequested &&
                        ex is not OperationCanceledException &&
                        (ex is not EngineException ee || (ee.Kind != EngineErrorKind.RateLimited && ee.Kind != EngineErrorKind.Network || ee.Message.StartsWith("HTTP ", StringComparison.Ordinal))))
                    {
                        if (ex is EngineException { Kind: EngineErrorKind.RateLimited })
                        {
                        }
                        else
                        {
                            await _account.InvalidateCatalogAsync().ConfigureAwait(false);
                        }
                    }

                    throw;
                }

                if (!hasNext)
                {
                    break;
                }

                yield return enumerator.Current;
            }
        }
        finally
        {
            if (enumerator is not null)
            {
                await enumerator.DisposeAsync().ConfigureAwait(false);
            }
        }
    }

    public async IAsyncEnumerable<ParagraphAnswer> TranslateBatchAsync(
        IReadOnlyList<TranslationRequest> requests,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(requests);
        if (requests.Count == 0)
        {
            yield break;
        }

        var token = await _account.GetAccessTokenAsync(ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        var catalogBytes = await _account.GetModelCatalogAsync(token, _httpClient, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();

        string chosenModel;
        try
        {
            chosenModel = SelectModel(catalogBytes, _preferredModel);
        }
        catch
        {
            await _account.InvalidateCatalogAsync().ConfigureAwait(false);
            throw;
        }

        var body = new JsonObject
        {
            ["model"] = chosenModel,
            ["stream"] = true,
            ["store"] = false,
            ["instructions"] = TextBatchTranslationProtocol.BuildSystemPrompt(requests[0].TargetLanguage, TextBatchTranslationProtocol.ResolveBatchSourceLanguage(requests)),
            ["input"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "user",
                    ["content"] = TextBatchTranslationProtocol.BuildUserPrompt(requests),
                },
            },
        };

        if (!chosenModel.Contains("-pro", StringComparison.OrdinalIgnoreCase))
        {
            if (chosenModel.StartsWith("gpt-6", StringComparison.OrdinalIgnoreCase) ||
                chosenModel.StartsWith("gpt-5.", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning"] = new JsonObject { ["effort"] = "none" };
            }
            else if (chosenModel.StartsWith("gpt-5", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning"] = new JsonObject { ["effort"] = "minimal" };
            }
        }

        using var httpRequest = SafeHttp.CreateJsonPost(new Uri(ChatGptClientConfig.ResponsesEndpoint), body.ToJsonString(), token);
        var scanner = new IncrementalJsonObjectScanner();
        var seen = new HashSet<int>();
        await foreach (var piece in SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Responses, ct).ConfigureAwait(false))
        {
            foreach (var objJson in scanner.Append(piece))
            {
                if (TextBatchTranslationProtocol.TryParseItem(objJson, requests.Count, out var ans) && seen.Add(ans.Index))
                {
                    yield return ans;
                }
            }
        }
    }

    public async IAsyncEnumerable<ImageParagraphTranslation> StreamImageParagraphsAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        [EnumeratorCancellation] CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(image);
        ArgumentNullException.ThrowIfNull(paragraphs);
        if (paragraphs.Count == 0)
        {
            yield break;
        }

        var token = await _account.GetAccessTokenAsync(ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        var catalogBytes = await _account.GetModelCatalogAsync(token, _httpClient, ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();

        string chosenModel;
        try
        {
            chosenModel = SelectModel(catalogBytes, _preferredModel);
        }
        catch
        {
            await _account.InvalidateCatalogAsync().ConfigureAwait(false);
            throw;
        }

        var body = BuildImageRequestBody(chosenModel, image, paragraphs);
        using var httpRequest = SafeHttp.CreateJsonPost(new Uri(ChatGptClientConfig.ResponsesEndpoint), body.ToJsonString(), token);
        var expectedByIndex = paragraphs.ToDictionary(p => p.Index);
        var seen = new HashSet<int>();
        var scanner = new IncrementalJsonObjectScanner();
        var rawBuffer = new StringBuilder();
        var totalBytes = 0;

        IAsyncEnumerator<string>? enumerator = null;
        try
        {
            enumerator = SafeHttp.StreamSseAsync(_httpClient, httpRequest, SseFormat.Responses, ct).GetAsyncEnumerator(ct);
            while (true)
            {
                bool hasNext;
                try
                {
                    hasNext = await enumerator.MoveNextAsync().ConfigureAwait(false);
                }
                catch (Exception ex) when (!ct.IsCancellationRequested && ex is not OperationCanceledException)
                {
                    if (ex is EngineException ee &&
                        ee.Kind is not (EngineErrorKind.RateLimited or EngineErrorKind.Unauthorized or EngineErrorKind.Timeout) &&
                        !ImageVisionProtocol.IsLikelyVisionUnsupportedError(ee) &&
                        (ee.Kind != EngineErrorKind.Network || ee.Message.StartsWith("HTTP ", StringComparison.Ordinal)))
                    {
                        await _account.InvalidateCatalogAsync().ConfigureAwait(false);
                    }

                    throw;
                }

                if (!hasNext)
                {
                    break;
                }

                var piece = enumerator.Current;
                ImageVisionProtocol.AppendBounded(rawBuffer, ref totalBytes, piece);
                foreach (var objJson in scanner.Append(piece))
                {
                    if (ImageVisionProtocol.TryParseStreamingItem(objJson, expectedByIndex, seen, out var item))
                    {
                        yield return item;
                    }
                }
            }
        }
        finally
        {
            if (enumerator is not null)
            {
                await enumerator.DisposeAsync().ConfigureAwait(false);
            }
        }

        if (seen.Count == 0)
        {
            foreach (var fallbackItem in ImageVisionProtocol.ParseResponse(rawBuffer.ToString(), paragraphs))
            {
                yield return fallbackItem;
            }
        }
    }

    public async Task<IReadOnlyList<ImageParagraphTranslation>> TranslateImageParagraphsAsync(
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs,
        CancellationToken ct = default)
    {
        var results = new List<ImageParagraphTranslation>(paragraphs.Count);
        await foreach (var item in StreamImageParagraphsAsync(image, paragraphs, ct).ConfigureAwait(false))
        {
            results.Add(item);
        }

        return results;
    }

    public static JsonObject BuildImageRequestBody(
        string chosenModel,
        ImagePayload image,
        IReadOnlyList<ImageParagraphInput> paragraphs)
    {
        var dataUrl = $"data:{image.MimeType};base64,{Convert.ToBase64String(image.Bytes)}";
        var body = new JsonObject
        {
            ["model"] = chosenModel,
            ["stream"] = true,
            ["store"] = false,
            ["instructions"] = ImageVisionProtocol.BuildSystemPrompt(),
            ["input"] = new JsonArray
            {
                new JsonObject
                {
                    ["role"] = "user",
                    ["content"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["type"] = "input_image",
                            ["image_url"] = dataUrl,
                            ["detail"] = "high",
                        },
                        new JsonObject
                        {
                            ["type"] = "input_text",
                            ["text"] = ImageVisionProtocol.BuildUserPrompt(paragraphs, image.PixelWidth, image.PixelHeight),
                        },
                    },
                },
            },
        };

        if (!chosenModel.Contains("-pro", StringComparison.OrdinalIgnoreCase))
        {
            if (chosenModel.StartsWith("gpt-6", StringComparison.OrdinalIgnoreCase) ||
                chosenModel.StartsWith("gpt-5.", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning"] = new JsonObject { ["effort"] = "none" };
            }
            else if (chosenModel.StartsWith("gpt-5", StringComparison.OrdinalIgnoreCase))
            {
                body["reasoning"] = new JsonObject { ["effort"] = "minimal" };
            }
        }

        return body;
    }

    public static async Task<IReadOnlyList<string>> FetchAvailableModelsAsync(
        ChatGptAccountService account,
        HttpClient? httpClient = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(account);
        using var ownedClient = httpClient is null ? SafeHttp.CreateClient() : null;
        var client = httpClient ?? ownedClient!;
        await account.InvalidateCatalogAsync().ConfigureAwait(false);
        var token = await account.GetAccessTokenAsync(ct).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();
        var catalogBytes = await account.GetModelCatalogAsync(token, client, ct).ConfigureAwait(false);
        return ParseAvailableTextModels(catalogBytes);
    }

    public static IReadOnlyList<string> ParseAvailableTextModels(ReadOnlySpan<byte> catalogUtf8)
    {
        var all = ParseCatalogModels(catalogUtf8);
        var filtered = new List<string>(all.Count);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var id in all)
        {
            if (ModelCatalog.IsSupportedTextModelId(id) && seen.Add(id))
            {
                filtered.Add(id);
            }
        }

        return filtered;
    }

    public static List<string> ParseCatalogModels(ReadOnlySpan<byte> catalogUtf8)
    {
        List<string> available = [];
        try
        {
            using var doc = JsonDocument.Parse(catalogUtf8.ToArray());
            var root = doc.RootElement;
            if (root.TryGetProperty("models", out var modelsArr) && modelsArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var m in modelsArr.EnumerateArray())
                {
                    if (m.ValueKind == JsonValueKind.Object &&
                        m.TryGetProperty("visibility", out var vis) && vis.GetString() == "list" &&
                        m.TryGetProperty("slug", out var slug) && slug.ValueKind == JsonValueKind.String &&
                        !string.IsNullOrEmpty(slug.GetString()))
                    {
                        available.Add(slug.GetString()!);
                    }
                }
            }
            else if (root.TryGetProperty("data", out var dataArr) && dataArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var m in dataArr.EnumerateArray())
                {
                    if (m.ValueKind == JsonValueKind.Object &&
                        m.TryGetProperty("id", out var id) && id.ValueKind == JsonValueKind.String &&
                        !string.IsNullOrEmpty(id.GetString()))
                    {
                        available.Add(id.GetString()!);
                    }
                }
            }
            else
            {
                throw new EngineException(EngineErrorKind.InvalidResponse, "Couldn't load the ChatGPT model list.");
            }
        }
        catch (JsonException ex)
        {
            throw new EngineException(EngineErrorKind.InvalidResponse, "Couldn't load the ChatGPT model list.", ex);
        }

        return available;
    }

    public static string SelectModel(ReadOnlySpan<byte> catalogUtf8, string preferred)
    {
        var available = ParseCatalogModels(catalogUtf8);

        if (!string.IsNullOrEmpty(preferred))
        {
            if (!available.Contains(preferred, StringComparer.Ordinal))
            {
                throw new EngineException(EngineErrorKind.NotConfigured, "This model is unavailable on the selected ChatGPT plan.");
            }

            return preferred;
        }

        foreach (var candidate in PreferredDefaultModels)
        {
            if (available.Contains(candidate, StringComparer.Ordinal))
            {
                return candidate;
            }
        }

        if (available.Count == 0)
        {
            throw new EngineException(EngineErrorKind.NotConfigured, "No models are available on this ChatGPT plan.");
        }

        return available[0];
    }
}

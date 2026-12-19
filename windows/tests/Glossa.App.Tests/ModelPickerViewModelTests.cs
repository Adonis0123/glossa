using Glossa.App.Services;
using Glossa.App.ViewModels;
using Glossa.Core;
using Glossa.Core.Generated;
using Glossa.Engines;
using Xunit;

namespace Glossa.App.Tests;

public sealed class ModelPickerViewModelTests
{
    [Fact]
    public async Task SettingsViewModel_ModelPickers_DefaultFastest_SupportCustomAndRefreshGracefully()
    {
        var persistence = new InMemorySettingsPersistence(new Settings());
        var secrets = new InMemorySecretStore();
        secrets.SetSecret(SecretKeys.GeminiKey, "AIzaTestKey12345");
        var startup = new StubStartupRegistration();
        var updater = new AppUpdaterService(isStubMode: true);

        var shouldFailFetch = false;
        var vm = new SettingsViewModel(
            persistence,
            secrets,
            startup,
            updater,
            modelFetcher: (kind, _, _) =>
            {
                if (shouldFailFetch)
                {
                    throw new EngineException(EngineErrorKind.Network, "HTTP 404");
                }

                return Task.FromResult<IReadOnlyList<string>>(
                    kind == EngineKind.Gemini
                        ? ["gemini-3.5-flash-lite", "gemini-helium", "gemini-experimental-2027"]
                        : ["gpt-6-luna", "gpt-6.4-custom"]);
            });

        // Default fastest models selected without opening custom box
        Assert.Equal(0, vm.GeminiModelPicker.SelectedChoiceIndex);
        Assert.False(vm.GeminiModelPicker.IsCustomSelected);
        Assert.Equal("gemini-3.5-flash-lite", vm.GeminiModelPicker.Choices[0].Value);
        Assert.Contains(vm.GeminiModelPicker.Choices, c => c.Value == "gemini-helium");

        Assert.Equal(0, vm.ChatGptModelPicker.SelectedChoiceIndex);
        Assert.False(vm.ChatGptModelPicker.IsCustomSelected);
        Assert.Equal(string.Empty, vm.ChatGptModelPicker.Choices[0].Value);

        Assert.Equal(0, vm.ClaudeCodeModelPicker.SelectedChoiceIndex);
        Assert.False(vm.ClaudeCodeModelPicker.IsCustomSelected);
        Assert.Equal("haiku", vm.ClaudeCodeModelPicker.Choices[0].Value);

        // Selecting Gemini Helium persists immediately
        var heliumIndex = vm.GeminiModelPicker.Choices.ToList().FindIndex(c => c.Value == "gemini-helium");
        Assert.True(heliumIndex > 0);
        vm.GeminiModelPicker.SelectedChoiceIndex = heliumIndex;
        Assert.Equal("gemini-helium", vm.GeminiModel);
        Assert.Equal("gemini-helium", persistence.Load().Engines.GeminiModel);

        // Selecting Custom… reveals text box and persists manual ID
        vm.GeminiModelPicker.SelectedChoiceIndex = vm.GeminiModelPicker.Choices.Count - 1;
        Assert.True(vm.GeminiModelPicker.IsCustomSelected);
        vm.GeminiModelPicker.CustomModelText = "gemini-custom-fast";
        Assert.Equal("gemini-custom-fast", vm.GeminiModel);

        // Refreshing appends account-discovered models while keeping presets first
        await vm.GeminiModelPicker.RefreshModelsAsync();
        Assert.True(vm.GeminiModelPicker.IsStatusSuccess);
        Assert.Contains(vm.GeminiModelPicker.Choices, c => c.Value == "gemini-experimental-2027");
        Assert.Equal("gemini-3.5-flash-lite", vm.GeminiModelPicker.Choices[0].Value);

        // Fetch failure keeps presets and custom text intact without throwing
        shouldFailFetch = true;
        await vm.GeminiModelPicker.RefreshModelsAsync();
        Assert.True(vm.GeminiModelPicker.IsStatusError);
        Assert.Equal("gemini-custom-fast", vm.GeminiModel);

        // API Key provider preset fills BaseUrl and fastest default model
        var deepSeekIndex = vm.ApiKeyProviderDisplayNames.ToList().IndexOf("DeepSeek");
        Assert.True(deepSeekIndex > 0);
        vm.SelectedApiKeyProviderIndex = deepSeekIndex;
        Assert.Equal("https://api.deepseek.com", vm.ApiKeyBaseUrl);
        Assert.Equal("deepseek-flash", vm.ApiKeyModel);
        Assert.False(vm.ApiKeyModelPicker.IsCustomSelected);

        // WPF ItemsSource refresh writing -1 must not clear provider presets
        vm.SelectedApiKeyProviderIndex = -1;
        Assert.Equal("https://api.deepseek.com", vm.ApiKeyBaseUrl);
        Assert.Equal(deepSeekIndex, vm.SelectedApiKeyProviderIndex);
        Assert.False(vm.ApiKeyModelPicker.IsCustomSelected);

        // Removing Gemini key clears previously fetched account models
        vm.SelectedEngineForConfig = EngineKind.Gemini;
        vm.RemoveSecretForSelectedEngine();
        Assert.DoesNotContain(vm.GeminiModelPicker.Choices, c => c.Value == "gemini-experimental-2027");
    }
}

#!/usr/bin/env python3

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SHARED_DIR = REPO_ROOT / "shared"

SWIFT_TO_SHARED_PROP = {
    "nsCard": "card",
    "nsPopover": "popover",
    "nsBorder": "border",
}

def load_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))

def hex_int(val: str) -> int:
    return int(val.lstrip("#"), 16)

def parse_swift_color_call(expr: str) -> tuple[int, int, int, int]:
    rgb_match = re.search(r"rgb\(0x([0-9A-Fa-f]{6})\)", expr)
    if rgb_match:
        v = int(rgb_match.group(1), 16)
        return (v, v, v, v)

    adap_match = re.search(
        r"Adaptive\(\s*light:\s*\.init\(hex:\s*0x([0-9A-Fa-f]{6})[^)]*\)\s*,\s*dark:\s*\.init\(hex:\s*0x([0-9A-Fa-f]{6})[^)]*\)"
        r"(?:\s*,\s*highContrastLight:\s*\.init\(hex:\s*0x([0-9A-Fa-f]{6})[^)]*\))?"
        r"(?:\s*,\s*highContrastDark:\s*\.init\(hex:\s*0x([0-9A-Fa-f]{6})[^)]*\))?",
        expr,
    )
    if adap_match:
        light = int(adap_match.group(1), 16)
        dark = int(adap_match.group(2), 16)
        hc_light = int(adap_match.group(3), 16) if adap_match.group(3) else light
        hc_dark = int(adap_match.group(4), 16) if adap_match.group(4) else dark
        return (light, dark, hc_light, hc_dark)

    dyn_match = re.search(
        r"(?:nsDynamic|dynamic)\(\s*light:\s*0x([0-9A-Fa-f]{6})\s*,\s*dark:\s*0x([0-9A-Fa-f]{6})"
        r"(?:\s*,\s*increased:\s*\(\s*0x([0-9A-Fa-f]{6})\s*,\s*0x([0-9A-Fa-f]{6})\s*\))?\s*\)",
        expr,
    )
    if not dyn_match:
        raise ValueError(f"Unrecognized Swift color expression: {expr}")
    light = int(dyn_match.group(1), 16)
    dark = int(dyn_match.group(2), 16)
    hc_light = int(dyn_match.group(3), 16) if dyn_match.group(3) else light
    hc_dark = int(dyn_match.group(4), 16) if dyn_match.group(4) else dark
    return (light, dark, hc_light, hc_dark)

def json_color_tuple(entry: dict) -> tuple[int, int, int, int]:
    light = hex_int(entry["light"])
    dark = hex_int(entry["dark"])
    hc_light = hex_int(entry["highContrastLight"]) if "highContrastLight" in entry else light
    hc_dark = hex_int(entry["highContrastDark"]) if "highContrastDark" in entry else dark
    return (light, dark, hc_light, hc_dark)

def check_theme_parity(errors: list[str]) -> int:
    theme_swift = (REPO_ROOT / "Sources" / "Glossa" / "Theme.swift").read_text(encoding="utf-8")
    picker_swift = (REPO_ROOT / "Sources" / "Glossa" / "ThemePicker.swift").read_text(encoding="utf-8")
    theme_json = load_json(SHARED_DIR / "tokens" / "theme.json")
    checked = 0

    for pal_name in ("amber", "blue", "green", "neutral"):
        disp = theme_json["palettes"][pal_name]["displayName"]
        picker_match = re.search(
            rf'case \.{pal_name}:\s*UIStrings\.text\(\s*"([^"]+)"\s*,\s*"([^"]+)"\s*\)',
            picker_swift,
        )
        if not picker_match:
            errors.append(
                f"[ThemePicker] Missing case .{pal_name} in Sources/Glossa/ThemePicker.swift. "
                "Fix: align palette display names in shared/tokens/theme.json."
            )
        elif (picker_match.group(1), picker_match.group(2)) != (disp["en"], disp["zh-Hans"]):
            errors.append(
                f"[ThemePicker] {pal_name} displayName mismatch: Swift={(picker_match.group(1), picker_match.group(2))} "
                f"vs JSON={(disp['en'], disp['zh-Hans'])}. "
                "Fix: update displayName in shared/tokens/theme.json and rerun python3 shared/scripts/generate.py."
            )
        checked += 1

        block_match = re.search(
            rf"fileprivate static let {pal_name} = Palette\((.*?)\n    \)",
            theme_swift,
            re.DOTALL,
        )
        if not block_match:
            errors.append(
                f"[Theme] Missing palette '{pal_name}' in Sources/Glossa/Theme.swift. "
                "Fix: align palette names in shared/tokens/theme.json."
            )
            continue
        pal_colors = theme_json["palettes"][pal_name]["colors"]
        seen_props: set[str] = set()
        for line in block_match.group(1).splitlines():
            line = line.strip().rstrip(",")
            if not line or ":" not in line:
                continue
            prop, expr = line.split(":", 1)
            prop = SWIFT_TO_SHARED_PROP.get(prop.strip(), prop.strip())
            seen_props.add(prop)
            swift_tuple = parse_swift_color_call(expr)
            if prop not in pal_colors:
                errors.append(
                    f"[Theme] Palette '{pal_name}' missing token '{prop}' in shared/tokens/theme.json. "
                    "Fix: add token to shared/tokens/theme.json and run python3 shared/scripts/generate.py."
                )
                continue
            json_tuple = json_color_tuple(pal_colors[prop])
            if swift_tuple != json_tuple:
                errors.append(
                    f"[Theme] {pal_name}.{prop} mismatch: Swift={[hex(x) for x in swift_tuple]} "
                    f"vs JSON={[hex(x) for x in json_tuple]}. "
                    "Fix: update shared/tokens/theme.json and rerun python3 shared/scripts/generate.py."
                )
            checked += 1

        missing_in_swift = set(pal_colors.keys()) - seen_props
        if missing_in_swift:
            errors.append(
                f"[Theme] Extra tokens in shared/tokens/theme.json for '{pal_name}': {sorted(missing_in_swift)}. "
                "Fix: keep shared/tokens/theme.json aligned with Sources/Glossa/Theme.swift."
            )

    for status_name, entry in theme_json["status"].items():
        m = re.search(rf"static let {status_name}\s*=\s*(.+)", theme_swift)
        if not m:
            errors.append(
                f"[Theme] Status token '{status_name}' not found in Sources/Glossa/Theme.swift. "
                "Fix: align status keys in shared/tokens/theme.json."
            )
            continue
        swift_tuple = parse_swift_color_call(m.group(1))
        json_tuple = json_color_tuple(entry)
        if swift_tuple != json_tuple:
            errors.append(
                f"[Theme] status.{status_name} mismatch: Swift={[hex(x) for x in swift_tuple]} "
                f"vs JSON={[hex(x) for x in json_tuple]}. "
                "Fix: update shared/tokens/theme.json and rerun python3 shared/scripts/generate.py."
            )
        checked += 1

    for r_key, r_val in theme_json["radii"].items():
        if not re.search(rf"enum Radius[\s\S]*?static let {r_key}:\s*CGFloat\s*=\s*{r_val}\b", theme_swift):
            errors.append(
                f"[Theme] Radius.{r_key}={r_val} mismatch vs Sources/Glossa/Theme.swift. "
                "Fix: update radii in shared/tokens/theme.json."
            )
        checked += 1

    for f_key, f_val in theme_json["fontSizes"].items():
        if not re.search(rf"enum FontSize[\s\S]*?static let {f_key}:\s*CGFloat\s*=\s*{f_val}\b", theme_swift):
            errors.append(
                f"[Theme] FontSize.{f_key}={f_val} mismatch vs Sources/Glossa/Theme.swift. "
                "Fix: update fontSizes in shared/tokens/theme.json."
            )
        checked += 1

    motion = theme_json["motion"]
    for name, ms in (("touch", motion["touchMs"]), ("feedback", motion["feedbackMs"]), ("selection", motion["selectionMs"])):
        sec_str = f"{ms / 1000.0:.2f}"
        if f"duration: {sec_str}" not in theme_swift:
            errors.append(
                f"[Theme] Motion.{name} ({sec_str}s) not found in Sources/Glossa/Theme.swift. "
                "Fix: update motion in shared/tokens/theme.json."
            )
        checked += 1

    return checked

def normalize_swift_interp(text: str) -> str:
    return re.sub(r"\\\(([A-Za-z_][A-Za-z0-9_]*)\)", r"{\1}", text)

def check_strings_parity(errors: list[str]) -> int:
    strings_swift = (REPO_ROOT / "Sources" / "Glossa" / "Strings.swift").read_text(encoding="utf-8")
    common = load_json(SHARED_DIR / "strings" / "common.json")
    macos = load_json(SHARED_DIR / "strings" / "macos.json")
    placeholders = macos.get("placeholders", {})

    merged_pairs: set[tuple[str, str]] = set()
    for source in (common["sections"], macos.get("sections", {})):
        for sec_entries in source.values():
            for item in sec_entries.values():
                en = item["en"]
                zh = item["zh-Hans"]
                for k, v in placeholders.items():
                    en = en.replace("{" + k + "}", v)
                    zh = zh.replace("{" + k + "}", v)
                merged_pairs.add((en, zh))

    text_calls = re.findall(
        r'text\(\s*"((?:[^"\\]|\\.)*)"\s*,\s*"((?:[^"\\]|\\.)*)"\s*\)',
        strings_swift,
        re.DOTALL,
    )
    checked = 0
    for raw_en, raw_zh in text_calls:
        # WHY: Interpolated Swift labels are resolved at runtime, outside the static string table.
        norm_en = raw_en.replace("\\(name(of: permission))", "{permission}").replace("\\(name(kind))", "{name}")
        norm_zh = raw_zh.replace("\\(name(of: permission))", "{permission}").replace("\\(name(kind))", "{name}")
        norm_en = normalize_swift_interp(norm_en)
        norm_zh = normalize_swift_interp(norm_zh)
        if (norm_en, norm_zh) not in merged_pairs:
            errors.append(
                f"[Strings] Swift pair ({norm_en!r}, {norm_zh!r}) missing from shared/strings/{{common,macos}}.json. "
                "Fix: add or align the string in shared/strings/common.json or shared/strings/macos.json, "
                "then run python3 shared/scripts/generate.py."
            )
        checked += 1

    return checked

def check_engines_parity(errors: list[str]) -> int:
    http_swift = (REPO_ROOT / "Sources" / "GlossaEngines" / "HTTP.swift").read_text(encoding="utf-8")
    gemini_swift = (REPO_ROOT / "Sources" / "GlossaEngines" / "GeminiEngine.swift").read_text(encoding="utf-8")
    model_catalog_swift = (REPO_ROOT / "Sources" / "GlossaCore" / "ModelCatalog.swift").read_text(encoding="utf-8")
    claude_swift = (REPO_ROOT / "Sources" / "GlossaEngines" / "ClaudeCodeEngine.swift").read_text(encoding="utf-8")
    cache_swift = (REPO_ROOT / "Sources" / "GlossaCore" / "TranslationCache.swift").read_text(encoding="utf-8")
    translator_swift = (REPO_ROOT / "Sources" / "GlossaCore" / "Translator.swift").read_text(encoding="utf-8")
    engine_swift = (REPO_ROOT / "Sources" / "GlossaCore" / "TranslationEngine.swift").read_text(encoding="utf-8")
    trial_swift = (REPO_ROOT / "Sources" / "Glossa" / "EngineTrial.swift").read_text(encoding="utf-8")

    prompts = load_json(SHARED_DIR / "engines" / "prompts.json")
    defaults = load_json(SHARED_DIR / "engines" / "defaults.json")

    checks: list[tuple[str, str, str]] = [
        ("HTTP.swift injectionGuard", prompts["injectionGuard"], http_swift),
        ("HTTP.swift termLookupRule", prompts["termLookupRule"], http_swift),
        ("HTTP.swift paragraphRule", prompts["paragraphRule"], http_swift),
        ("HTTP.swift wordPairsRule", prompts["wordPairsRule"].replace("\n", "\\n"), http_swift),
        ("HTTP.swift writingRule", prompts["writingRule"], http_swift),
        ("ClaudeCodeEngine.swift systemPrompt", prompts["claudeCode"]["systemPrompt"], claude_swift),
        ("ClaudeCodeEngine.swift userTurnPrefix", prompts["claudeCode"]["userTurnPrefix"], claude_swift),
        ("EngineTrial.swift testSentence", defaults["trial"]["testSentence"], trial_swift),
        ("EngineTrial.swift 15s timeout", f".seconds({defaults['trial']['timeoutSeconds']})", trial_swift),
        ("Translator.swift firstPieceTimeout", f"firstPieceTimeout: Duration = .seconds({defaults['timeouts']['firstPieceTimeoutSeconds']})", translator_swift),
        ("Translator.swift noFallbackTimeout", f"noFallbackTimeout: Duration = .seconds({defaults['timeouts']['noFallbackTimeoutSeconds']})", translator_swift),
        ("TranslationCache.swift capacity", f"capacity: Int = {defaults['cache']['capacity']}", cache_swift),
        ("TranslationCache.swift lifetime", f"lifetime: Duration = .seconds({defaults['cache']['lifetimeSeconds']})", cache_swift),
        ("TranslationCache.swift maxInputBytes", f"<= {defaults['cache']['maxInputBytes']}", cache_swift),
        ("TranslationCache.swift maxResultBytes", f"maxResultBytes = {defaults['cache']['maxResultBytes']}", cache_swift),
        ("TranslationEngine.swift wordLimit", f"wordLimit = {defaults['limits']['wordLimit']}", engine_swift),
        ("ModelCatalog.swift defaultGeminiModel", f'"{defaults["defaults"]["geminiModel"]}"', model_catalog_swift),
        ("ModelCatalog.swift geminiModelsBaseURL", f'"{defaults["defaults"]["geminiModelsBaseUrl"]}"', model_catalog_swift),
        ("GeminiEngine.swift thinkingLevel", f'"{defaults["defaults"]["geminiThinkingLevel"]}"', gemini_swift),
    ]

    for group_key in ("gemini", "chatGPT", "claudeCode"):
        for preset in defaults.get("modelPresets", {}).get(group_key, []):
            checks.append((f"ModelCatalog.swift {group_key} preset {preset['id'] or 'auto'}", f'id: "{preset["id"]}"', model_catalog_swift))

    for provider in defaults.get("modelPresets", {}).get("apiKeyProviders", []):
        checks.append((f"ModelCatalog.swift provider {provider['id']} baseURL", f'baseURL: "{provider["baseURL"]}"', model_catalog_swift))
        for model in provider.get("models", []):
            checks.append((f"ModelCatalog.swift provider {provider['id']} model {model['id']}", f'id: "{model["id"]}"', model_catalog_swift))

    for label, needle, haystack in checks:
        if needle not in haystack:
            errors.append(
                f"[Engines] Mismatch for {label}: expected {needle!r}. "
                "Fix: align shared/engines/{prompts,defaults}.json with Swift sources and run python3 shared/scripts/generate.py."
            )

    for host in defaults["defaults"]["allowedPlainHttpHosts"]:
        if f'"{host}"' not in http_swift:
            errors.append(
                f"[Engines] Allowed plain HTTP host {host!r} missing in Sources/GlossaEngines/HTTP.swift. "
                "Fix: update allowedPlainHttpHosts in shared/engines/defaults.json."
            )

    return len(checks) + len(defaults["defaults"]["allowedPlainHttpHosts"])

def main() -> int:
    errors: list[str] = []
    theme_count = check_theme_parity(errors)
    string_count = check_strings_parity(errors)
    engine_count = check_engines_parity(errors)

    if errors:
        sys.stderr.write(f"macOS parity check FAILED ({len(errors)} error(s)):\n")
        for err in errors:
            sys.stderr.write(f"  - {err}\n")
        return 1

    print(
        f"OK: 100% macOS parity verified ({theme_count} theme tokens, "
        f"{string_count} bilingual UI strings, {engine_count} engine constants/prompts)."
    )
    return 0

if __name__ == "__main__":
    raise SystemExit(main())

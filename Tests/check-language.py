"""Run on macOS with python3 Tests/check-language.py, without touching app preferences."""
import json
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "ConnectUI"
books = json.loads((root / "Manual.json").read_text())
resources = {p.parent.stem: json.loads(subprocess.check_output(
    ["plutil", "-convert", "json", "-o", "-", p]))
    for p in root.glob("*.lproj/Localizable.strings")}
assert resources.keys() == books.keys()

# DemoWorkspace declares a literal Swift array. This check accepts JSON-compatible string literals.
workspace = (root / "Model/DemoWorkspace.swift").read_text()
declarations = re.findall(r"^\s*static let teams\s*=\s*(\[[^\]]+\])\s*$", workspace, re.MULTILINE)
assert len(declarations) == 1, "Expected one literal DemoWorkspace.teams array"
try:
    teams = json.loads(declarations[0])
except json.JSONDecodeError as error:
    raise AssertionError("Expected a JSON-compatible DemoWorkspace.teams array") from error
expected = {"North Studio": "demo", "Coral Labs": "coral"}
assert teams == list(expected), ("DemoWorkspace.teams changed", teams)
for lang, guide in books.items():
    assert guide.get("language") == lang, (lang, "manual language", guide.get("language"))
    widgets, = [p for p in guide["pages"] if p["id"] == "widgets"]
    assert widgets["images"] == ["widget-sales", "widget-overview", "widget-status", "widget-reviews"]
    assert len(widgets["steps"]) >= 2, lang
    for key in ["How to add widgets", "Sales reports", "Overview", "Review status", "Latest reviews",
                "WidgetGuide.prepare", "WidgetGuide.search", "WidgetGuide.add", "WidgetGuide.drag"]:
        assert resources[lang][key].strip(), (lang, key)
    for device in ("Mac", "iPhone", "iPad"):
        assert device in resources[lang]["WidgetGuide." + device], (lang, device)
        directory = root / "ManualScreens" / lang
        if device != "Mac":
            directory /= device
        for name in widgets["images"]:
            image = directory / (name + ".webp")
            assert image.read_bytes()[8:12] == b"WEBP", image
    demos = [p for p in guide["pages"] if p["id"] == "demo"]
    assert len(demos) == 1, (lang, "expected one demo chapter")
    page = demos[0]
    assert page.get("teams") == teams, (lang, "team order", page.get("teams"), teams)
    assert page.get("images") == list(expected.values()), (lang, "team images", page.get("images"))
    for device in ("", "iPhone", "iPad"):
        for key in page["images"]:
            image = root / "ManualScreens" / lang / device / (key + ".webp")
            assert image.is_file(), image


def placeholders(s):
    return sorted(re.findall(r"%(?:\d+\$)?(lld|@|d|f)", s))
for lang, strings in resources.items():
    assert strings.keys() == resources["en"].keys(), lang
    for key, value in strings.items():
        assert value and placeholders(key) == placeholders(value), (lang,key)
swift = (root / "Constants.swift").read_text().split("enum Theme:")[0]
with tempfile.TemporaryDirectory() as temp:
    path = Path(temp) / "main.swift"
    path.write_text(swift + r"""
let domain = "ConnectUI.LanguageTest." + UUID().uuidString
let defaults = UserDefaults(suiteName: domain)!
defer { defaults.removePersistentDomain(forName: domain) }
func load() -> LocaleConstants { .restored(defaults: defaults, domain: domain) }
func stored() -> [String]? { defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String] }
precondition(load() == .system && stored() == nil)
for (tag, expected) in ["zh_Hant":"zh-Hant","zh-TW":"zh-Hant","zh-HK":"zh-Hant","zh-MO":"zh-Hant","zh-Hans-HK":"zh-Hans","es-MX":"es","fr-CA":"fr","de-DE":"de","en-US":"en","ko-KR":"ko","ja-JP":"ja"] {
  precondition(LocaleConstants.match(tag)?.rawValue == expected)
}
defaults.set("zh_Hant", forKey: "selectedLocale")
precondition(load() == .zh_Hant && stored() == ["zh-Hant"])
precondition(defaults.string(forKey:"selectedLocale") == nil)
defaults.set("en", forKey:"selectedLocale")
precondition(load() == .zh_Hant && defaults.string(forKey:"selectedLocale") == nil)
for choice in LocaleConstants.allCases where choice != .system {
  choice.save(to:defaults)
  precondition(load() == choice && stored() == [choice.rawValue])
}
LocaleConstants.system.save(to:defaults)
precondition(load() == .system && stored() == nil)
LocaleConstants.zh_Hant.save(to:defaults)
defaults.setVolatileDomain(["AppleLanguages":["ja"]], forName: UserDefaults.argumentDomain)
precondition(load() == .ja && stored() == ["zh-Hant"])
defaults.removeVolatileDomain(forName: UserDefaults.argumentDomain)
print(LocaleConstants.allCases.dropFirst().map(\.rawValue).sorted().joined(separator:","))
""")
    result = subprocess.check_output(["swift", str(path)], text=True)
    assert result.strip().split(",") == sorted(books)
print(f"Passed {len(books)} languages, {len(resources['en'])} keys, formats and isolated selection checks")

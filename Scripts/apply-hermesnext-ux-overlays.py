#!/usr/bin/env python3
"""Build-time UX overlays for HermesNext (keeps upstream Git tree untouched)."""
import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def warning(message):
    print(f"::warning::HermesNext UX overlay: {message}", file=sys.stderr)


def apply_apps_and_tools_cancel_fix(root):
    """Ignore CancellationError in AppsAndToolsModel refresh/load paths so pull-to-refresh or quick dismiss never flashes a false error."""
    target = root / "App/Model/AppsAndToolsModel.swift"
    if not target.is_file():
        warning("apps and tools cancel fix: AppsAndToolsModel.swift missing; keeping upstream")
        return False
    original = target.read_text()
    patches = [
        (
            "            appsError = nil\n"
            "        } catch {\n"
            "            if ConnectorErrorReason(error: error) == .needsNousAuth {",
            "            appsError = nil\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            "            if ConnectorErrorReason(error: error) == .needsNousAuth {",
        ),
        (
            "            } else {\n"
            "                appsBlock = .signIn\n"
            "            }\n"
            "        } catch {\n"
            "            appsBlock = .signIn\n"
            "            appsError = .appsUnread(error, gateway: gatewayName)\n"
            "        }",
            "            } else {\n"
            "                appsBlock = .signIn\n"
            "            }\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            "            appsBlock = .signIn\n"
            "            appsError = .appsUnread(error, gateway: gatewayName)\n"
            "        }",
        ),
        (
            "                presetsError = nil\n"
            "            } catch {\n"
            '                presetsError = .pluginList(error, what: String(localized: "the suggested MCP servers"), gateway: gatewayName, stale: !presets.isEmpty)\n'
            "            }\n"
            "        } catch {\n"
            '            serversError = .pluginList(error, what: String(localized: "MCP servers"), gateway: gatewayName, stale: !gatewayServers.isEmpty)\n'
            "        }",
            "                presetsError = nil\n"
            "            } catch is CancellationError {\n"
            "                return\n"
            "            } catch {\n"
            '                presetsError = .pluginList(error, what: String(localized: "the suggested MCP servers"), gateway: gatewayName, stale: !presets.isEmpty)\n'
            "            }\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            '            serversError = .pluginList(error, what: String(localized: "MCP servers"), gateway: gatewayName, stale: !gatewayServers.isEmpty)\n'
            "        }",
        ),
        (
            "                catalogPlugins = try await client.catalogPlugins()\n"
            "            } catch {\n"
            '                pluginsDetailsError = .pluginList(error, what: String(localized: "the plugin catalog"), gateway: gatewayName, stale: true)\n'
            "            }",
            "                catalogPlugins = try await client.catalogPlugins()\n"
            "            } catch is CancellationError {\n"
            "                return\n"
            "            } catch {\n"
            '                pluginsDetailsError = .pluginList(error, what: String(localized: "the plugin catalog"), gateway: gatewayName, stale: true)\n'
            "            }",
        ),
        (
            "                skills = try await client.skillNames()\n"
            "            } catch {\n"
            "                // Each plugin keeps the tools and skills it listed last.",
            "                skills = try await client.skillNames()\n"
            "            } catch is CancellationError {\n"
            "                return\n"
            "            } catch {\n"
            "                // Each plugin keeps the tools and skills it listed last.",
        ),
        (
            "            pluginAdds = adds\n"
            "        } catch {\n"
            '            pluginsError = .pluginList(error, what: String(localized: "plugins"), gateway: gatewayName, stale: !gatewayPlugins.isEmpty)\n'
            "        }",
            "            pluginAdds = adds\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            '            pluginsError = .pluginList(error, what: String(localized: "plugins"), gateway: gatewayName, stale: !gatewayPlugins.isEmpty)\n'
            "        }",
        ),
        (
            "            gatewayToolsets = try await client.toolsets()\n"
            "            toolsetsError = nil\n"
            "        } catch {\n"
            '            toolsetsError = .pluginList(error, what: String(localized: "toolsets"), gateway: gatewayName, stale: !gatewayToolsets.isEmpty)\n'
            "        }",
            "            gatewayToolsets = try await client.toolsets()\n"
            "            toolsetsError = nil\n"
            "        } catch is CancellationError {\n"
            "            return\n"
            "        } catch {\n"
            '            toolsetsError = .pluginList(error, what: String(localized: "toolsets"), gateway: gatewayName, stale: !gatewayToolsets.isEmpty)\n'
            "        }",
        ),
    ]
    updated = original
    for expected, replacement in patches:
        if updated.count(expected) != 1:
            warning("apps and tools cancel fix: anchor changed; keeping upstream")
            return False
        updated = updated.replace(expected, replacement, 1)
    target.write_text(updated)
    return True


def apply_relative_time_localization(root):
    """Localize shortRelative minute/hour suffixes so zh-Hans lists do not mix Chinese and English."""
    target = root / "App/Support/Formatting.swift"
    if not target.is_file():
        warning("relative time localization: Formatting.swift missing; keeping upstream")
        return False
    original = target.read_text()
    expected = (
        '        if interval < 3600 { return "\\(Int(interval / 60))m" }\n'
        '        if Calendar.current.isDateInToday(date) { return "\\(Int(interval / 3600))h" }'
    )
    replacement = (
        '        if interval < 3600 { return String(localized: "\\(Int(interval / 60))m") }\n'
        '        if Calendar.current.isDateInToday(date) { return String(localized: "\\(Int(interval / 3600))h") }'
    )
    if original.count(expected) != 1:
        warning("relative time localization: anchor changed; keeping upstream")
        return False
    target.write_text(original.replace(expected, replacement, 1))
    return True


def apply(root):
    return {
        "apps_and_tools_cancel_fix": apply_apps_and_tools_cancel_fix(root),
        "relative_time_localization": apply_relative_time_localization(root),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()
    result = apply(ROOT)
    print(json.dumps(result))
    if args.report:
        args.report.write_text(json.dumps(result, indent=2) + "\n")


if __name__ == "__main__":
    main()

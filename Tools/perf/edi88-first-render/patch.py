from pathlib import Path
p = Path("Apps/iOS/App/BoazApp.swift")
source = p.read_text()
tag = "            RootView()\n"
assert source.count(tag) == 1
overlay = """                .overlay(alignment: .bottomTrailing) {
                    if ProcessInfo.processInfo.environment["EDI88_FIRST_RENDER"] == "1" {
                        EDI88FirstRenderProbe().frame(width: 2, height: 2)
                    }
                }
"""
p.write_text(source.replace(tag, tag + overlay))

from pathlib import Path
p=Path("Apps/iOS/App/BoazApp.swift")
s=p.read_text()
marker="                .task { await model.start() }"
assert s.count(marker)==1
s=s.replace(marker,marker+'''
                .task {
                    if ProcessInfo.processInfo.arguments.contains("-EDI88Hosted") {
                        await EDI88Hosted.run(model)
                    }
                }
''')
p.write_text(s)

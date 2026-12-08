# Ask: scope and model

## Scope: all spaces and profiles, on purpose

Ask searches every tab you had in the last 90 days, open or closed, on all your devices, in **every space and every profile**. This is intended (PLAN-22 space-aware Ask, PLAN-23 Ask everywhere). It is not a bug. A question typed in one space can list tabs and history pages from another.

Where a result comes from is shown on the row (for example "From your pages · this Mac · Weekend").

Not part of the scope: Incognito and private windows, and the page itself. Only a short summary of each page is kept and synced (see Page Memory in the README).

"This page" always means the current tab. Ask must not switch space or open another tab to answer a question about the current page (issue #220).

## For demos and screenshots

Use a clean profile so results show only public pages. A shot of the result list on Chen's real profile would show his own tabs and history, and the files must not go into a repo.

## Model

Ask runs on Apple's on-device model today. Chen decided on 2026-12-03 that Apple's cloud model (Private Cloud Compute) may be used in addition to the local one. This is not built yet. When it ships, the README privacy wording ("Nothing goes to a server") and the privacy page must change in the same PR, and must-haves.md stays Chen's to change.

Accuracy work this feeds: wrong facts and wrong source chips (#221), and "Apple Intelligence couldn't finish".

For #221, verify a current-page question with a competing tab open that contains a different year or duration.
Ask a Wikipedia founding-year question and a recipe total-time question, then navigate the original tab before
opening the chip: it should still open the page actually read, in its original profile. Switch tabs mid-question
and retry without snippets: neither case should borrow a prior page or attach a guessed search result. Keep
structured recipe metadata (for example `totalTime` absent from readable text), Markdown formatting, and model
failures as separate checks; the citation guard does not make an arbitrary on-page claim true.

//! Converts Boaz's combined content-blocking `rules.txt` (EasyList + EasyPrivacy + Boaz tracker hosts, exactly as
//! `prepare-assets.py` assembles it for the Mac engine) into WebKit content-blocker JSON.
//!
//! The Boaz tracker-hosts section is left out: the app compiles those hosts as its own list from
//! `ContentBlocking.domains`, the same array `prepare-assets.py` reads them from.
//!
//! usage: boaz-webkit-rules RULES_TXT OUTPUT_JSON REPORT_JSON

use adblock::content_blocking::{CbRule, CbType};
use adblock::lists::{FilterSet, ParseOptions};
use serde_json::json;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::process::ExitCode;

/// Marks the start of the Boaz tracker-hosts section in rules.txt (written by `prepare-assets.py`).
const TRACKER_SECTION: &str = "! Boaz tracker hosts; third-party only";
/// WebKit refuses a `WKContentRuleList` with more rules than this.
const WEBKIT_RULE_LIMIT: usize = 150_000;
/// Element-hiding selectors WebKit can't parse: Adblock's extended selectors and style injections. WebKit joins
/// hiding selectors into shared style rules, so one bad selector would switch off hiding for its whole group.
/// Same list as `ContentBlocking.webKitCompatible`, applied here so the bundled file is clean.
const EXTENDED_SELECTORS: &[&str] = &[
    ":has-text(", ":-abp-", ":contains(", ":xpath(", ":matches-css", ":upward(", ":remove(", ":style(",
    ":matches-path(", ":min-text-length(", ":watch-attr(", "[-ext-", "{",
];

/// Trigger fields WebKit treats as unordered sets.
const SET_KEYS: &[&str] = &["resource-type", "load-type", "if-domain", "unless-domain", "if-top-url", "unless-top-url"];

fn hex(data: &[u8]) -> String {
    Sha256::digest(data).iter().map(|b| format!("{b:02x}")).collect()
}

fn type_name(rule: &CbRule) -> String {
    serde_json::to_value(&rule.action.typ)
        .ok()
        .and_then(|v| v.as_str().map(str::to_owned))
        .unwrap_or_else(|| "unknown".into())
}

fn run(args: &[String]) -> Result<(), String> {
    let [_, input, output, report] = args else {
        return Err("usage: boaz-webkit-rules RULES_TXT OUTPUT_JSON REPORT_JSON".into());
    };
    let raw = std::fs::read(input).map_err(|e| format!("read {input}: {e}"))?;
    let text = std::str::from_utf8(&raw).map_err(|e| format!("rules.txt is not UTF-8: {e}"))?;

    let starts: Vec<usize> = text.match_indices(TRACKER_SECTION).map(|(i, _)| i).collect();
    let [start] = starts[..] else {
        return Err(format!("expected exactly one tracker section header, found {}", starts.len()));
    };
    if start != 0 && text.as_bytes()[start - 1] != b'\n' {
        return Err("tracker section header is not at the start of a line".into());
    }
    let lists = &text[..start];
    let tracker_lines = text[start..].lines().filter(|l| !l.starts_with('!') && !l.trim().is_empty()).count();

    let mut set = FilterSet::new(true);
    set.add_filter_list(lists.to_owned(), ParseOptions::default());
    let (rules, used) = set
        .into_content_blocking()
        .map_err(|()| "content-blocking conversion refused (FilterSet not in debug mode)".to_string())?;

    let converted_total = rules.len();
    let mut dropped_selectors = 0usize;
    let kept: Vec<CbRule> = rules
        .into_iter()
        .filter(|rule| {
            let extended = matches!(rule.action.typ, CbType::CssDisplayNone)
                && rule.action.selector.as_deref().is_some_and(|s| EXTENDED_SELECTORS.iter().any(|x| s.contains(x)));
            dropped_selectors += usize::from(extended);
            !extended
        })
        .collect();
    if kept.len() > WEBKIT_RULE_LIMIT {
        return Err(format!("{} rules exceed WebKit's {WEBKIT_RULE_LIMIT}-rule limit", kept.len()));
    }

    let mut by_type: BTreeMap<String, usize> = BTreeMap::new();
    for rule in &kept {
        *by_type.entry(type_name(rule)).or_default() += 1;
    }
    // Rule order is meaningful (ignore-previous-rules), so it stays as converted. The arrays inside a trigger are sets
    // to WebKit, and `resource-type` comes from a HashSet, so they're sorted to make the output reproducible.
    let mut values = serde_json::to_value(&kept).map_err(|e| format!("encode: {e}"))?;
    for rule in values.as_array_mut().into_iter().flatten() {
        if let Some(trigger) = rule.get_mut("trigger").and_then(|t| t.as_object_mut()) {
            for key in SET_KEYS {
                if let Some(list) = trigger.get_mut(*key).and_then(|v| v.as_array_mut()) {
                    list.sort_by_cached_key(|v| v.to_string());
                    list.dedup();
                }
            }
        }
    }
    let encoded = serde_json::to_vec(&values).map_err(|e| format!("encode: {e}"))?;
    std::fs::write(output, &encoded).map_err(|e| format!("write {output}: {e}"))?;

    let source_rules = lists.lines().filter(|l| !l.starts_with('!') && !l.starts_with('[') && !l.trim().is_empty()).count();
    let summary = json!({
        "schema_version": 1,
        "input_sha256": hex(&raw),
        "output_sha256": hex(&encoded),
        "output_bytes": encoded.len(),
        "source_rules": source_rules,
        "source_rules_converted": used.len(),
        "tracker_section_rules_left_to_app": tracker_lines,
        "webkit_rules": kept.len(),
        "webkit_rules_by_type": by_type,
        "dropped_extended_selectors": dropped_selectors,
        "converted_before_selector_filter": converted_total,
        "webkit_rule_limit": WEBKIT_RULE_LIMIT,
    });
    let pretty = serde_json::to_string_pretty(&summary).map_err(|e| e.to_string())? + "\n";
    std::fs::write(report, pretty.as_bytes()).map_err(|e| format!("write {report}: {e}"))?;
    print!("{pretty}");
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().collect();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(message) => {
            eprintln!("boaz-webkit-rules: {message}");
            ExitCode::FAILURE
        }
    }
}

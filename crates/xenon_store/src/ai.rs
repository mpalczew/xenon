use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

const REPO_SKILL_DIRS: &[&str] = &[
    ".agents/skills",
    ".claude/skills",
    ".gemini/skills",
    ".codex/skills",
    ".grok/skills",
];

const GLOBAL_SKILL_DIRS: &[&str] = &[
    ".agents/skills",
    ".claude/skills",
    ".gemini/skills",
    ".gemini/config/skills",
    ".codex/skills",
    ".grok/skills",
];

const INSTRUCTION_FILES: &[&str] = &[
    "AGENTS.md",
    "CLAUDE.md",
    "GEMINI.md",
    "PRODUCT.md",
    ".cursorrules",
    ".github/copilot-instructions.md",
];

const RULE_DIRS: &[&str] = &[".claude/rules", ".agents/rules"];

const CONFIG_FILES: &[&str] = &[
    ".mcp.json",
    ".claude/settings.json",
    ".claude/settings.local.json",
    ".gemini/settings.json",
];

const COMMAND_DIRS: &[&str] = &[".claude/commands", ".agents/commands"];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AiItem {
    pub name: String,
    pub display_path: String,
    pub abs_path: PathBuf,
    pub description: Option<String>,
    pub command: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct AiInventory {
    pub skills: Vec<AiItem>,
    pub instructions: Vec<AiItem>,
    pub config: Vec<AiItem>,
    pub global_skills: Vec<AiItem>,
}

impl AiInventory {
    pub fn has_repo_items(&self) -> bool {
        !self.skills.is_empty() || !self.instructions.is_empty() || !self.config.is_empty()
    }
}

pub fn scan_ai(root: Option<&Path>) -> AiInventory {
    let mut inv = AiInventory::default();
    if let Some(root) = root {
        inv.skills = scan_skill_roots(root, REPO_SKILL_DIRS, "");
        inv.instructions = scan_instructions(root);
        inv.config = scan_config(root);
    }
    if let Some(home) = std::env::var_os("HOME").map(PathBuf::from) {
        inv.global_skills = scan_skill_roots(&home, GLOBAL_SKILL_DIRS, "~/");
    }
    inv
}

fn scan_skill_roots(base: &Path, dirs: &[&str], prefix: &str) -> Vec<AiItem> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for rel_dir in dirs {
        let dir = base.join(rel_dir);
        let Ok(entries) = fs::read_dir(&dir) else {
            continue;
        };
        let mut children: Vec<_> = entries.flatten().collect();
        children.sort_by_key(|e| e.file_name());
        for entry in children {
            let folder = entry.file_name();
            let Some(folder_str) = folder.to_str() else {
                continue;
            };
            let skill_file = entry.path().join("SKILL.md");
            if !skill_file.is_file() {
                continue;
            }
            let key = fs::canonicalize(&skill_file).unwrap_or_else(|_| skill_file.clone());
            if !seen.insert(key) {
                continue;
            }
            let (meta_name, description) = read_skill_meta(&skill_file);
            let name = meta_name.unwrap_or_else(|| folder_str.to_string());
            let command = Some(format!("/{name}"));
            let display_path = format!("{prefix}{rel_dir}/{folder_str}/SKILL.md");
            out.push(AiItem {
                name,
                display_path,
                abs_path: skill_file,
                description,
                command,
            });
        }
    }
    out.sort_by(|a, b| {
        a.name
            .to_lowercase()
            .cmp(&b.name.to_lowercase())
            .then_with(|| a.display_path.cmp(&b.display_path))
    });
    out
}

fn scan_instructions(root: &Path) -> Vec<AiItem> {
    let mut out = Vec::new();
    for rel in INSTRUCTION_FILES {
        let abs = root.join(rel);
        if abs.is_file() {
            out.push(AiItem {
                name: (*rel).to_string(),
                display_path: (*rel).to_string(),
                abs_path: abs,
                description: None,
                command: None,
            });
        }
    }
    for rel_dir in RULE_DIRS {
        collect_md_files(root, rel_dir, &mut out);
    }
    out
}

fn scan_config(root: &Path) -> Vec<AiItem> {
    let mut out = Vec::new();
    for rel in CONFIG_FILES {
        let abs = root.join(rel);
        if abs.is_file() {
            out.push(AiItem {
                name: (*rel).to_string(),
                display_path: (*rel).to_string(),
                abs_path: abs,
                description: None,
                command: None,
            });
        }
    }
    for rel_dir in COMMAND_DIRS {
        collect_md_files(root, rel_dir, &mut out);
    }
    out
}

fn collect_md_files(root: &Path, rel_dir: &str, out: &mut Vec<AiItem>) {
    let Ok(entries) = fs::read_dir(root.join(rel_dir)) else {
        return;
    };
    let mut children: Vec<_> = entries.flatten().collect();
    children.sort_by_key(|e| e.file_name());
    for entry in children {
        let path = entry.path();
        if !path.is_file() {
            continue;
        }
        let Some(fname) = entry.file_name().to_str().map(str::to_string) else {
            continue;
        };
        let display_path = format!("{rel_dir}/{fname}");
        let name = fname.strip_suffix(".md").unwrap_or(&fname).to_string();
        out.push(AiItem {
            name,
            display_path,
            abs_path: path,
            description: None,
            command: None,
        });
    }
}

fn read_skill_meta(path: &Path) -> (Option<String>, Option<String>) {
    let Ok(text) = fs::read_to_string(path) else {
        return (None, None);
    };
    parse_skill_meta(&text)
}

fn parse_skill_meta(text: &str) -> (Option<String>, Option<String>) {
    let mut lines = text.lines();
    if lines.next().map(str::trim) != Some("---") {
        return (None, None);
    }
    let mut name = None;
    let mut desc = None;
    for line in lines {
        let trimmed = line.trim();
        if trimmed == "---" {
            break;
        }
        if let Some(rest) = trimmed.strip_prefix("name:") {
            let v = unquote(rest.trim());
            if !v.is_empty() {
                name = Some(v);
            }
        } else if let Some(rest) = trimmed.strip_prefix("description:") {
            let v = unquote(rest.trim());
            if !v.is_empty() {
                desc = Some(v);
            }
        }
    }
    (name, desc)
}

fn unquote(s: &str) -> String {
    s.strip_prefix('"')
        .and_then(|v| v.strip_suffix('"'))
        .or_else(|| s.strip_prefix('\'').and_then(|v| v.strip_suffix('\'')))
        .unwrap_or(s)
        .to_string()
}

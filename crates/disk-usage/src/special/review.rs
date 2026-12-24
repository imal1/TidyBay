use super::{Index, Item, Tool};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::time::{SystemTime, UNIX_EPOCH};

pub const PAGE: usize = 100;

#[derive(Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Query {
    pub text: String,
    pub category: String,
    pub source: String,
    pub days: u32,
    pub sort: String,
    pub offset: usize,
    pub selected_only: bool,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Change {
    One { id: usize, on: bool },
    Visible { on: bool },
    Keep { id: usize },
    Clear,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Row<'a> {
    #[serde(flatten)]
    pub item: &'a Item,
    pub checked: bool,
    pub context: bool,
    pub copies: usize,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Page<'a> {
    pub rows: Vec<Row<'a>>,
    pub total: usize,
    pub bytes: u64,
    pub groups: usize,
    pub matches: usize,
    pub offset: usize,
    pub selected: usize,
    pub selected_bytes: u64,
    pub selected_manual: usize,
    pub export_only: bool,
    pub outside: usize,
    pub can_select: bool,
    pub revision: u64,
    pub issues: &'a [String],
    pub skipped: usize,
    pub categories: &'a [String],
    pub sources: &'a [String],
}

impl Query {
    fn predicate(&self) -> impl Fn(&Item) -> bool + '_ {
        let q = self;
        let term = q.text.trim().to_lowercase();
        let cutoff = if q.days == 0 {
            i64::MAX
        } else {
            let now = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs() as i64;
            now - i64::from(q.days) * 86400
        };
        move |item: &Item| {
            (q.category.is_empty() || q.category == item.category)
                && (q.source.is_empty() || q.source == item.source)
                && item.modified <= cutoff
                && (term.is_empty()
                    || item.path.to_string_lossy().to_lowercase().contains(&term)
                    || item.title.to_lowercase().contains(&term)
                    || item.source.to_lowercase().contains(&term)
                    || item.category.to_lowercase().contains(&term))
        }
    }
}

impl Index {
    fn matches(&self, q: &Query, matches: &impl Fn(&Item) -> bool) -> Vec<usize> {
        if q.selected_only {
            return self
                .items
                .iter()
                .filter(|item| self.selected.contains(&item.id))
                .map(|i| i.id)
                .collect();
        }
        if self.tool == Tool::Duplicates {
            // A search always shows the entire matching family, including
            // the survivor, even when the matching filename differs.
            let matched: HashSet<_> = self
                .items
                .iter()
                .filter(|i| matches(i))
                .filter_map(|i| i.group)
                .collect();
            self.items
                .iter()
                .filter(|item| item.group.is_some_and(|g| matched.contains(&g)))
                .map(|i| i.id)
                .collect()
        } else {
            self.items
                .iter()
                .filter(|i| matches(i))
                .map(|i| i.id)
                .collect()
        }
    }

    fn bulk_candidate(&self, item: &Item) -> bool {
        item.disabled.is_none()
            && !item.manual
            && item.group.is_none_or(|g| {
                // The first entry is the preferred survivor. Never override a manual choice.
                item.suggested && !self.selected.contains(&self.groups[&g][0])
            })
    }

    pub fn page(&self, q: &Query) -> Page<'_> {
        let matches = q.predicate();
        let mut ids = self.matches(q, &matches);
        if self.tool != Tool::Duplicates {
            ids.sort_unstable_by(|a, b| {
                let x = &self.items[*a];
                let y = &self.items[*b];
                match q.sort.as_str() {
                    "name" => x.title.cmp(&y.title),
                    "old" => x.modified.cmp(&y.modified),
                    "new" => y.modified.cmp(&x.modified),
                    _ => y.bytes.cmp(&x.bytes),
                }
                .then(x.path.cmp(&y.path))
            });
        }
        let offset = (q.offset / PAGE).min(ids.len().saturating_sub(1) / PAGE) * PAGE;
        let rows = ids
            .iter()
            .skip(offset)
            .take(PAGE)
            .map(|&id| {
                let item = &self.items[id];
                Row {
                    item,
                    checked: self.selected.contains(&id),
                    context: !q.selected_only && item.group.is_some() && !matches(item),
                    copies: item
                        .group
                        .and_then(|g| self.groups.get(&g))
                        .map_or(0, Vec::len),
                }
            })
            .collect();
        let visible_selected = self
            .selected
            .iter()
            .filter(|&&id| q.selected_only || matches(&self.items[id]))
            .count();
        let can_select = ids.iter().any(|&id| {
            self.bulk_candidate(&self.items[id])
                && !self.selected.contains(&id)
                && (self.tool != Tool::Duplicates || matches(&self.items[id]))
        });
        let selected_bytes = self
            .selected
            .iter()
            .fold(0u64, |n, &id| n.saturating_add(self.items[id].bytes));
        Page {
            rows,
            total: self.items.len(),
            bytes: self.bytes,
            groups: self.groups.len(),
            matches: ids.len(),
            offset,
            selected: self.selected.len(),
            selected_bytes,
            export_only: self.selected.iter().any(|&id| self.items[id].export_only),
            selected_manual: self
                .selected
                .iter()
                .filter(|&&id| self.items[id].manual)
                .count(),
            outside: self.selected.len() - visible_selected,
            can_select,
            revision: self.revision,
            issues: &self.issues,
            skipped: self.skipped,
            categories: &self.categories,
            sources: &self.sources,
        }
    }

    pub fn change(&mut self, q: &Query, change: Change) -> Result<(), String> {
        if self.consumed {
            return Err("请重新扫描".into());
        }
        match change {
            Change::Clear => self.selected.clear(),
            Change::One { id, on } => {
                let item = self.items.get(id).ok_or("未知项目")?;
                if on {
                    if let Some(reason) = &item.disabled {
                        return Err(reason.clone());
                    }
                    if let Some(g) = item.group
                        && self.groups[&g]
                            .iter()
                            .all(|&other| other == id || self.selected.contains(&other))
                    {
                        return Err("每组至少保留一份。可使用“保留这份”切换。".into());
                    }
                    self.selected.insert(id);
                } else {
                    self.selected.remove(&id);
                }
            }
            Change::Keep { id } => {
                let matches = q.predicate();
                let g = self
                    .items
                    .get(id)
                    .and_then(|i| i.group)
                    .ok_or("未知重复组")?;
                for &other in &self.groups[&g] {
                    if other == id || self.items[other].disabled.is_some() {
                        self.selected.remove(&other);
                    } else if matches(&self.items[other]) {
                        self.selected.insert(other);
                    }
                }
            }
            Change::Visible { on } => {
                let matches = q.predicate();
                let ids = self.matches(q, &matches);
                for id in ids {
                    let item = &self.items[id];
                    if self.tool == Tool::Duplicates && !matches(item) {
                        continue;
                    }
                    if !on {
                        self.selected.remove(&id);
                        continue;
                    }
                    if self.bulk_candidate(item) {
                        self.selected.insert(id);
                    }
                }
            }
        }
        self.revision += 1;
        Ok(())
    }
}

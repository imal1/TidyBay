use crate::scan::{Issue, Node, State, Totals, Tree};
use crate::{Kind, entry::Stamp};
use serde::{Deserialize, Serialize};

/// Angular fractions, measured clockwise from twelve, keep the layout independent
/// of pixel size and drawing toolkit. Narrow neighbors share one selectable arc.
const MIN_ARC: f64 = 1.0 / 300.0;
const RINGS: u8 = 4;
pub const PAGE_SIZE: usize = 100;

#[derive(Debug, Clone, Copy, Deserialize, Default, Eq, PartialEq)]
#[serde(rename_all = "camelCase")]
pub enum Metric {
    #[default]
    Allocated,
    Logical,
}

impl Node {
    fn bytes(&self, mode: Metric) -> u64 {
        match mode {
            Metric::Allocated => self.allocated,
            Metric::Logical => self.logical,
        }
    }
}

#[derive(Debug, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct ViewRequest {
    pub folder: u32,
    pub offset: usize,
    pub metric: Metric,
    pub search: String,
    pub largest: bool,
    /// Occupied physical space of a *whole* scanned volume, never of a subfolder.
    pub volume_used: Option<u64>,
}

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    pub id: u32,
    pub parent: u32,
    pub name: String,
    pub path: String,
    pub kind: Kind,
    pub state: State,
    pub allocated: u64,
    pub logical: u64,
    pub modified: i64,
    pub descendants: u32,
    pub incomplete: bool,
    pub package: bool,
    pub rank: usize,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ArcSlice {
    pub start: f64,
    pub end: f64,
    pub level: u8,
    pub color: usize,
    pub item: Option<Item>,
    pub bytes: u64,
    pub folder: u32,
    pub offset: usize,
    // Nonzero for a group of small siblings. No item + zero count = hidden space.
    pub count: usize,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Page<'a> {
    pub folder: Item,
    pub trail: Vec<Item>,
    pub count: usize,
    pub offset: usize,
    pub rows: Vec<Item>,
    pub arcs: Vec<ArcSlice>,
    pub hidden: u64,
    pub totals: Totals,
    pub issues: &'a [Issue],
}

impl Tree {
    /// Recheck only the displayed page after returning from Finder. Missing or
    /// replaced entries stay visible until the next scan, with their old sizes.
    pub fn stale_items(&self, ids: &[u32]) -> Result<Vec<u32>, String> {
        if ids.len() > PAGE_SIZE {
            return Err("一次只能检查一页项目".into());
        }
        if self.remote.is_some() {
            return Ok(Vec::new());
        }
        let mut stale = Vec::new();
        for &id in ids {
            let Some(node) = self.nodes.get(id as usize) else {
                return Err("扫描结果已更新".into());
            };
            if matches!(
                node.state,
                State::Restricted | State::OtherMount | State::Unreadable | State::Revisited
            ) {
                continue;
            }
            let path = self.path(id).unwrap();
            match std::fs::symlink_metadata(path) {
                Ok(metadata) => {
                    let now = Stamp::from_stat(&metadata);
                    if now.inode != node.stamp.inode
                        || now.device != node.stamp.device
                        || now.kind != node.stamp.kind
                        || (!node.is_dir() && now != node.stamp)
                    {
                        stale.push(id);
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => stale.push(id),
                Err(_) => {}
            }
        }
        Ok(stale)
    }

    pub fn item(&self, id: u32) -> Option<Item> {
        let node = self.nodes.get(id as usize)?;
        Some(Item {
            id,
            parent: node.parent,
            name: node.name.to_string_lossy().into_owned(),
            path: self.path(id)?.to_string_lossy().into_owned(),
            kind: node.stamp.kind,
            state: node.state,
            allocated: node.allocated,
            logical: node.logical,
            modified: node.stamp.modified,
            descendants: node.end - id - 1,
            incomplete: node.incomplete,
            package: node.package(),
            rank: 0,
        })
    }

    fn sorted(&self, ids: &mut [u32], metric: Metric, limit: usize) {
        let by_size = |a: &u32, b: &u32| {
            let left = &self.nodes[*a as usize];
            let right = &self.nodes[*b as usize];
            right
                .bytes(metric)
                .cmp(&left.bytes(metric))
                .then_with(|| left.name.cmp(&right.name))
                .then_with(|| a.cmp(b))
        };
        let limit = limit.min(ids.len());
        if limit < ids.len() {
            ids.select_nth_unstable_by(limit, by_size);
        }
        ids[..limit].sort_unstable_by(by_size);
    }

    pub fn view(&self, request: &ViewRequest) -> Result<Page<'_>, String> {
        let id = request.folder;
        let folder = self.item(id).ok_or("扫描结果已更新")?;
        if folder.kind != Kind::Directory {
            return Err("无法进入这个项目".into());
        }
        let mut trail = Vec::new();
        let mut ancestor = id;
        while ancestor != 0 {
            ancestor = self.nodes[ancestor as usize].parent;
            trail.push(self.item(ancestor).unwrap());
        }
        trail.reverse();
        let node = &self.nodes[id as usize];
        let metric = request.metric;
        let visible = node.bytes(metric);
        let hidden = if id == 0 && metric == Metric::Allocated {
            request
                .volume_used
                .unwrap_or_default()
                .saturating_sub(visible)
        } else {
            0
        };
        let total = visible.saturating_add(hidden);
        let mut arcs = Vec::new();
        let mut children = self.children(id).collect::<Vec<_>>();
        // No angularly distinct slice can appear after the first 300 entries.
        let needed = request.offset.saturating_add(PAGE_SIZE).max(301);
        self.sorted(&mut children, metric, needed);
        if visible != 0 {
            let mut map = Map {
                tree: self,
                metric,
                total: total as f64,
                arcs: &mut arcs,
            };
            map.ring(id, &children, 0, 0.0, 0);
        }
        if hidden != 0 {
            arcs.push(ArcSlice {
                start: visible as f64 / total as f64,
                end: 1.0,
                level: 0,
                color: 0,
                item: None,
                bytes: hidden,
                folder: 0,
                offset: 0,
                count: 0,
            });
        }

        let query = request.search.trim().to_lowercase();
        if request.largest || !query.is_empty() {
            children = (id + 1..node.end)
                .filter(|i| {
                    let child = &self.nodes[*i as usize];
                    (!request.largest || child.stamp.kind == Kind::File)
                        && (query.is_empty()
                            || child.name.to_string_lossy().to_lowercase().contains(&query))
                })
                .collect();
            self.sorted(&mut children, metric, needed);
        }
        let count = children.len();
        let offset = request.offset.min(count);
        let rows = children
            .into_iter()
            .enumerate()
            .skip(offset)
            .take(PAGE_SIZE)
            .map(|(rank, id)| {
                let mut item = self.item(id).unwrap();
                item.rank = rank;
                item
            })
            .collect();
        Ok(Page {
            folder,
            trail,
            count,
            offset,
            rows,
            arcs,
            hidden,
            totals: self.totals,
            issues: &self.issues,
        })
    }
}

struct Map<'a> {
    tree: &'a Tree,
    metric: Metric,
    total: f64,
    arcs: &'a mut Vec<ArcSlice>,
}

impl Map<'_> {
    fn ring(&mut self, folder: u32, children: &[u32], level: u8, mut start: f64, branch: usize) {
        for (rank, &id) in children.iter().enumerate() {
            let color = if level == 0 { rank } else { branch };
            let node = &self.tree.nodes[id as usize];
            let bytes = node.bytes(self.metric);
            let width = bytes as f64 / self.total;
            if width < MIN_ARC {
                let tail = &children[rank..];
                let remaining = tail.iter().fold(0u64, |total, child| {
                    total.saturating_add(self.tree.nodes[*child as usize].bytes(self.metric))
                });
                if remaining > 0 {
                    self.arcs.push(ArcSlice {
                        start,
                        end: (start + remaining as f64 / self.total).min(1.0),
                        level,
                        color,
                        item: None,
                        bytes: remaining,
                        folder,
                        offset: rank,
                        count: tail.len(),
                    });
                }
                break;
            }
            let end = (start + width).min(1.0);
            let mut item = self.tree.item(id).unwrap();
            item.rank = rank;
            let expand = item.kind == Kind::Directory && !item.package && level + 1 < RINGS;
            self.arcs.push(ArcSlice {
                start,
                end,
                level,
                color,
                item: Some(item),
                bytes,
                folder,
                offset: rank,
                count: 0,
            });
            if expand {
                let mut nested = self.tree.children(id).collect::<Vec<_>>();
                self.tree.sorted(&mut nested, self.metric, 301);
                self.ring(id, &nested, level + 1, start, color);
            }
            start = end;
        }
    }
}

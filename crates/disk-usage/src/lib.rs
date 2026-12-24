//! Flat disk index. Only one directory page and a bounded ring map cross the UI boundary.
#[cfg(target_os = "macos")]
mod authorization;
#[cfg(target_os = "macos")]
mod bulk;
pub mod cache;
pub mod cloud;
mod collector;
mod entry;
mod scan;
pub mod space;
pub mod special;
mod view;
pub mod visibility;

pub use collector::{Collected, Collector, Method, Outcome};
pub use entry::Kind;
pub use scan::{Control, Issue, Progress, State, Totals, Tree, scan};
pub use view::{ArcSlice, Item, Metric, PAGE_SIZE, Page, ViewRequest};

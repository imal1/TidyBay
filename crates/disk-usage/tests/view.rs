use disk_usage::{Control, Metric, PAGE_SIZE, ViewRequest, scan};
use std::fs;
use tempfile::tempdir;

#[test]
fn ranked_nested_rings_have_proportional_angles_and_breadcrumbs() {
    let dir = tempdir().unwrap();
    let root = dir.path();
    fs::create_dir_all(root.join("data/sub")).unwrap();
    fs::write(root.join("data/sub/doc"), [1; 20]).unwrap();
    fs::write(root.join("data/another"), [2; 40]).unwrap();
    fs::write(root.join("log"), [3; 40]).unwrap();
    let tree = scan(root, &Control::default()).unwrap();
    let mut request = ViewRequest {
        metric: Metric::Logical,
        ..Default::default()
    };
    let page = tree.view(&request).unwrap();
    assert_eq!(page.rows[0].name, "data");
    assert_eq!(page.rows[0].logical, 60);
    assert_eq!(page.rows[0].descendants, 3);
    assert_eq!(page.arcs[0].end, 0.6);
    assert_eq!(page.arcs[1].end, 0.4);
    assert_eq!(page.arcs[2].color, page.arcs[0].color);
    assert_eq!(page.arcs.last().unwrap().end, 1.0);
    request.folder = page.rows[0].id;
    let inner = tree.view(&request).unwrap();
    assert_eq!(inner.trail.len(), 1);
    assert_eq!(inner.trail[0].id, 0);
    assert_eq!(inner.rows[1].name, "sub");
    assert_eq!(inner.arcs.len(), 3);
    request.folder = inner.rows[0].id;
    assert!(tree.view(&request).is_err());
    request.folder = u32::MAX;
    assert!(tree.view(&request).is_err());
}

#[test]
fn hidden_space_belongs_only_to_the_volume_physical_view() {
    let dir = tempdir().unwrap();
    fs::create_dir(dir.path().join("empty")).unwrap();
    let tree = scan(dir.path(), &Control::default()).unwrap();
    let mut request = ViewRequest {
        volume_used: Some(4096),
        ..Default::default()
    };
    let page = tree.view(&request).unwrap();
    assert_eq!(page.hidden, 4096);
    assert_eq!(page.arcs[0].end, 1.0);
    request.metric = Metric::Logical;
    assert!(tree.view(&request).unwrap().arcs.is_empty());
    request.metric = Metric::Allocated;
    request.folder = 1;
    assert_eq!(tree.view(&request).unwrap().hidden, 0);
}

#[test]
fn small_items_group_on_map_but_remain_pageable() {
    let dir = tempdir().unwrap();
    for i in 0..401 {
        fs::write(dir.path().join(format!("item{i:03}")), [1]).unwrap();
    }
    let tree = scan(dir.path(), &Control::default()).unwrap();
    let mut request = ViewRequest {
        metric: Metric::Logical,
        ..Default::default()
    };
    let page = tree.view(&request).unwrap();
    assert_eq!(page.arcs.len(), 1);
    assert_eq!(page.arcs[0].count, 401);
    assert_eq!(page.count, 401);
    assert_eq!(page.rows.len(), PAGE_SIZE);
    request.offset = 400;
    let last = tree.view(&request).unwrap();
    assert_eq!(last.rows[0].name, "item400");
    request.offset = usize::MAX;
    assert!(tree.view(&request).unwrap().rows.is_empty());
}

#[test]
fn search_and_largest_include_nested_files_and_packages_are_folded() {
    let dir = tempdir().unwrap();
    fs::create_dir_all(dir.path().join("Example.app/Contents")).unwrap();
    fs::write(dir.path().join("Example.app/Contents/Doc"), [7; 12]).unwrap();
    fs::write(dir.path().join("DocTwo"), [7; 7]).unwrap();
    let tree = scan(dir.path(), &Control::default()).unwrap();
    let mut request = ViewRequest {
        metric: Metric::Logical,
        ..Default::default()
    };
    let page = tree.view(&request).unwrap();
    assert_eq!(page.arcs.len(), 2);
    assert!(page.rows[0].package);
    request.search = "dOC".to_owned();
    let results = tree.view(&request).unwrap();
    assert_eq!(results.count, 2);
    assert_eq!(results.rows[0].name, "Doc");
    request.search.clear();
    request.largest = true;
    assert_eq!(tree.view(&request).unwrap().rows[1].name, "DocTwo");
}

#[test]
fn external_changes_are_detected_on_the_visible_page_only() {
    let dir = tempdir().unwrap();
    fs::write(dir.path().join("a"), b"a").unwrap();
    fs::write(dir.path().join("b"), b"b").unwrap();
    fs::write(dir.path().join("c"), b"c").unwrap();
    let tree = scan(dir.path(), &Control::default()).unwrap();
    assert!(tree.stale_items(&[1, 2, 3]).unwrap().is_empty());
    fs::rename(dir.path().join("a"), dir.path().join("moved")).unwrap();
    fs::rename(dir.path().join("b"), dir.path().join("old")).unwrap();
    fs::write(dir.path().join("b"), b"new").unwrap();
    assert_eq!(tree.stale_items(&[1, 2, 3]).unwrap(), vec![1, 2]);
    assert!(tree.stale_items(&[1; PAGE_SIZE + 1]).is_err());
    assert!(tree.stale_items(&[u32::MAX]).is_err());
}

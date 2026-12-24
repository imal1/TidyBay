use disk_usage::{Control, scan};
use std::{
    fs,
    io::ErrorKind,
    os::unix::fs::{MetadataExt, symlink},
};
use tempfile::tempdir;

#[test]
fn nested_tree_is_stable_and_only_reads_metadata() {
    let dir = tempdir().unwrap();
    let root = dir.path();
    fs::create_dir_all(root.join("a/deep")).unwrap();
    fs::write(root.join("a/deep/note.txt"), b"1234567").unwrap();
    fs::create_dir(root.join("b")).unwrap();
    fs::hard_link(root.join("a/deep/note.txt"), root.join("b/again")).unwrap();
    fs::write(root.join(".hidden"), b"abc").unwrap();
    let control = Control::default();
    let tree = scan(root, &control).unwrap();
    assert_eq!(tree.totals.files, 3);
    assert_eq!(tree.totals.folders, 3);
    assert_eq!(tree.totals.logical, 10);
    assert_eq!(tree.totals.duplicate_links, 1);
    assert_eq!(tree.totals.inaccessible, 0);
    assert_eq!(tree.path(4).unwrap(), tree.root().join("a/deep/note.txt"));
    assert!(tree.path(7).is_none());
    assert_eq!(control.progress().totals.allocated, tree.totals.allocated);
}

#[test]
fn sibling_batches_keep_depth_first_ids_and_hard_link_ownership() {
    let dir = tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let original = root.join("00/sub/data");
    for n in 0..32 {
        let folder = root.join(format!("{n:02}/sub"));
        fs::create_dir_all(&folder).unwrap();
        if n == 0 {
            fs::write(&original, b"count only once").unwrap();
        } else {
            fs::hard_link(&original, folder.join("data")).unwrap();
        }
    }
    for _ in 0..3 {
        let tree = scan(&root, &Control::default()).unwrap();
        assert_eq!(tree.totals.files, 32);
        assert_eq!(tree.totals.folders, 64);
        assert_eq!(tree.totals.duplicate_links, 31);
        assert_eq!(tree.totals.logical, 15);
        for n in 0..32 {
            let id = 3 * n + 3;
            assert_eq!(
                tree.path(id).unwrap(),
                root.join(format!("{n:02}/sub/data"))
            );
            assert_eq!(tree.item(id).unwrap().logical, if n == 0 { 15 } else { 0 });
        }
    }
}

#[test]
fn sparse_file_uses_blocks_and_keeps_logical_size() {
    let dir = tempdir().unwrap();
    let file = fs::File::create(dir.path().join("sparse")).unwrap();
    file.set_len(1 << 32).unwrap();
    let tree = scan(dir.path(), &Control::default()).unwrap();
    assert_eq!(tree.totals.logical, 1 << 32);
    assert_eq!(
        tree.totals.allocated,
        file.metadata().unwrap().blocks() * 512
    );
}

#[test]
fn loops_and_links_outside_root_are_not_traversed() {
    let dir = tempdir().unwrap();
    let root = dir.path().join("root");
    fs::create_dir(&root).unwrap();
    fs::write(dir.path().join("private"), vec![1; 65536]).unwrap();
    symlink(&root, root.join("self")).unwrap();
    symlink(dir.path(), root.join("parent")).unwrap();
    symlink("does not exist", root.join("dangling")).unwrap();
    let tree = scan(&root, &Control::default()).unwrap();
    assert_eq!(tree.totals.folders, 0);
    assert_eq!(tree.totals.files, 3);
    assert!(tree.totals.logical < 65536);
}

#[test]
fn invalid_root_and_cancelled_scans_never_publish_a_tree() {
    let dir = tempdir().unwrap();
    let file = dir.path().join("file");
    fs::write(&file, b"data").unwrap();
    let control = Control::default();
    assert_eq!(
        scan(&file, &control).unwrap_err().kind(),
        ErrorKind::NotADirectory
    );
    control.cancel();
    assert_eq!(
        scan(dir.path(), &control).unwrap_err().kind(),
        ErrorKind::Interrupted
    );
}

#[test]
fn wide_directory_spans_multiple_native_batches() {
    let root = tempdir().unwrap();
    for i in 0..2500 {
        fs::File::create(root.path().join(format!("test-{i:04}"))).unwrap();
    }
    let tree = scan(root.path(), &Control::default()).unwrap();
    assert_eq!(tree.totals.files, 2500);
    assert_eq!(tree.path(2500).unwrap().file_name().unwrap(), "test-2499");
}

#[cfg(target_os = "macos")]
#[test]
fn apfs_exact_copies_are_counted_once_when_supported() {
    use std::{ffi::CString, os::unix::ffi::OsStrExt};
    let dir = tempdir().unwrap();
    let src = dir.path().join("src");
    let dst = dir.path().join("dst");
    fs::write(&src, vec![42; 65536]).unwrap();
    let from = CString::new(src.as_os_str().as_bytes()).unwrap();
    let to = CString::new(dst.as_os_str().as_bytes()).unwrap();
    // SAFETY: both C strings are live, distinct, and inside this test directory.
    if unsafe { libc::clonefile(from.as_ptr(), to.as_ptr(), 0) } != 0 {
        assert_eq!(
            std::io::Error::last_os_error().raw_os_error(),
            Some(libc::ENOTSUP)
        );
        return;
    }
    let tree = scan(dir.path(), &Control::default()).unwrap();
    assert_eq!(tree.totals.duplicate_clones, 1);
    assert_eq!(
        tree.totals.allocated,
        fs::metadata(src).unwrap().blocks() * 512
    );
    assert_eq!(tree.totals.logical, 2 * 65536);
}

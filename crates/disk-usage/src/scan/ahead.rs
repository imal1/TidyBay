//! Read local siblings ahead of the depth-first walk. Only the walk assigns
//! IDs, accounts for links and clones, and decides which results to publish.
use super::{Control, Entry, Kind, Reader, ordered};
use std::collections::VecDeque;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, mpsc};
use std::thread;

const WORKERS: usize = 6;
const WINDOW: usize = 8;
const MAX_PENDING: usize = 48;
const BATCH_FOLDERS: usize = 24;
const BATCH_ENTRIES: usize = 1024;

type Batch = VecDeque<(PathBuf, std::io::Result<Vec<Entry>>)>;

struct Job {
    path: PathBuf,
    device: u64,
    reply: mpsc::Sender<Batch>,
}

fn local_folder(entry: &Entry, device: u64) -> bool {
    entry
        .attributes
        .as_ref()
        .is_ok_and(|attr| attr.stamp.kind == Kind::Directory && attr.stamp.device == device)
}

impl Job {
    fn run(self, reader: &mut Reader, control: &Control) {
        // A short subtree per job keeps narrow, deeply nested paths parallel.
        let mut batch = Batch::new();
        let mut pending = vec![self.path];
        let mut remaining = BATCH_ENTRIES;
        while let Some(path) = pending.pop() {
            if control.check().is_err() {
                return;
            }
            let entries = match reader.bulk_limited(&path, control, remaining) {
                Ok(entries) => entries,
                Err(error) if error.kind() == std::io::ErrorKind::PermissionDenied => {
                    // Do not ask the system to open the same rejected directory again.
                    batch.push_back((path, Err(error)));
                    break;
                }
                Err(_) => break,
            };
            let entries = ordered(entries);
            remaining -= entries.len();
            let full = remaining == 0 || batch.len() + 1 == BATCH_FOLDERS;
            if !full {
                for child in entries
                    .iter()
                    .rev()
                    .filter(|e| local_folder(e, self.device))
                {
                    let next = path.join(&child.name);
                    if next != Path::new("/System/Volumes/Data") {
                        pending.push(next);
                    }
                }
            }
            batch.push_back((path, Ok(entries)));
            if full {
                break;
            }
        }
        let _ = self.reply.send(batch);
    }
}

pub(super) struct Queue {
    jobs: mpsc::SyncSender<Job>,
    pending: VecDeque<(PathBuf, mpsc::Receiver<Batch>)>,
    ready: Batch,
}

impl Queue {
    pub(super) fn start<'s, 'env>(
        scope: &'s thread::Scope<'s, 'env>,
        control: &'env Control,
        root: &Path,
        first: &[Entry],
    ) -> Option<Self> {
        if control.may_authorize()
            || !first.iter().any(|e| {
                e.attributes
                    .as_ref()
                    .is_ok_and(|a| a.stamp.kind == Kind::Directory)
            })
            || !crate::authorization::eligible(root)
        {
            return None;
        }
        let workers = thread::available_parallelism()
            .map_or(2, usize::from)
            .saturating_sub(1)
            .min(WORKERS);
        let (jobs, receiver) = mpsc::sync_channel::<Job>(MAX_PENDING);
        let receiver = Arc::new(Mutex::new(receiver));
        let mut started = 0;
        for _ in 0..workers {
            let receiver = Arc::clone(&receiver);
            let worker = thread::Builder::new().spawn_scoped(scope, move || {
                let mut reader = Reader::default();
                loop {
                    // Release the receiver lock before doing any disk I/O.
                    let Ok(job) = receiver.lock().unwrap().recv() else {
                        break;
                    };
                    if control.check().is_err() {
                        break;
                    }
                    job.run(&mut reader, control);
                }
            });
            if worker.is_err() {
                break;
            }
            started += 1;
        }
        (started > 0).then(|| Self {
            jobs,
            pending: VecDeque::new(),
            ready: Batch::new(),
        })
    }

    pub(super) fn take(
        &mut self,
        path: &Path,
        siblings: &[Entry],
        device: u64,
    ) -> Option<std::io::Result<Vec<Entry>>> {
        if let Some((expected, entries)) = self.ready.pop_front() {
            if path == expected {
                return Some(entries);
            }
            // A skipped or revisited directory can interrupt a prefetched prefix.
            self.ready.clear();
        }
        let current = self
            .pending
            .iter()
            .rposition(|(p, _)| p.as_os_str() == path.as_os_str())
            .and_then(|i| self.pending.remove(i));
        let parent = path.parent()?;
        for sibling in siblings
            .iter()
            .filter(|e| local_folder(e, device))
            .take(WINDOW)
        {
            let next = parent.join(&sibling.name);
            if next == Path::new("/System/Volumes/Data")
                || self
                    .pending
                    .iter()
                    .rev()
                    .any(|(p, _)| p.as_os_str() == next.as_os_str())
            {
                continue;
            }
            let (reply, result) = mpsc::channel();
            let job = Job {
                path: next.clone(),
                device,
                reply,
            };
            if self.jobs.try_send(job).is_err() {
                break;
            }
            // Deep paths must not lose all parallelism to distant ancestors.
            // Evicted folders fall back to the normal read if revisited.
            if self.pending.len() == MAX_PENDING {
                self.pending.pop_front();
            }
            self.pending.push_back((next, result));
        }
        let (_, result) = current?;
        self.ready = result.recv().ok()?;
        self.ready.pop_front().map(|(_, entries)| entries)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::fs::{MetadataExt, symlink};

    #[test]
    fn a_denied_prefetch_is_returned_to_the_walk() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let path = root.join("Documents");
        let mut control = Control::default();
        control.exclude_protected(&root, &root);
        let (reply, receiver) = mpsc::channel();
        Job {
            path: path.clone(),
            device: 0,
            reply,
        }
        .run(&mut Reader::default(), &control);
        let mut batch = receiver.recv().unwrap();
        let (attempt, result) = batch.pop_front().unwrap();
        assert_eq!(attempt, path);
        assert_eq!(
            result.err().unwrap().kind(),
            std::io::ErrorKind::PermissionDenied
        );
        assert!(batch.is_empty());
    }

    #[test]
    fn batch_respects_links_devices_and_cancellation() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        fs::create_dir_all(root.join("a/child")).unwrap();
        symlink(&root, root.join("a/loop")).unwrap();
        fs::create_dir(root.join("b")).unwrap();
        let dev = fs::metadata(&root).unwrap().dev();
        let control = Control::default();
        let run = |device| {
            let (reply, receiver) = mpsc::channel();
            Job {
                path: root.clone(),
                device,
                reply,
            }
            .run(&mut Reader::default(), &control);
            receiver
                .recv()
                .unwrap_or_default()
                .into_iter()
                .map(|(p, _)| p)
                .collect::<Vec<_>>()
        };
        assert_eq!(
            run(dev),
            [
                root.clone(),
                root.join("a"),
                root.join("a/child"),
                root.join("b")
            ]
        );
        assert_eq!(run(!dev).as_slice(), std::slice::from_ref(&root));
        control.cancel();
        assert!(run(dev).is_empty());
    }

    #[test]
    fn administrator_scans_never_prefetch() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        fs::create_dir(root.join("child")).unwrap();
        let control = Control::administrator_retry();
        let first = Reader::default().read(&root, &control).unwrap();
        thread::scope(|s| assert!(Queue::start(s, &control, &root, &first).is_none()));
    }
}

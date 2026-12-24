//! An explicit administrator retry can ask macOS to open a *directory* read-only.
//! authopen returns one fd over a private socket. The app never handles a password,
//! runs as root, or reuses this descriptor for cleanup or file content access.
use crate::Control;
use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::{self, Error, ErrorKind};
use std::mem::{size_of, zeroed};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
use std::os::unix::{ffi::OsStrExt, net::UnixStream};
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::Duration;

fn denied() -> Error {
    Error::new(ErrorKind::PermissionDenied, "未授权读取此目录")
}

pub fn eligible(root: &Path) -> bool {
    let Ok(name) = CString::new(root.as_os_str().as_bytes()) else {
        return false;
    };
    // SAFETY: statfs writes a complete record on success. The fixed system
    // filesystem type field is a NUL-terminated C string.
    unsafe {
        let mut info: libc::statfs = zeroed();
        if libc::statfs(name.as_ptr(), &mut info) != 0 || info.f_flags & libc::MNT_LOCAL as u32 == 0
        {
            return false;
        }
        matches!(
            CStr::from_ptr(info.f_fstypename.as_ptr()).to_bytes(),
            b"apfs" | b"hfs"
        )
    }
}

fn receive(socket: &UnixStream) -> io::Result<File> {
    let mut byte = 0u8;
    let mut data = libc::iovec {
        iov_base: (&raw mut byte).cast(),
        iov_len: 1,
    };
    let mut ancillary = [0usize; 8];
    // SAFETY: msghdr is a C structure of integer fields and nullable pointers.
    // iov and ancillary have sufficient lifetime and alignment for recvmsg.
    unsafe {
        let mut msg: libc::msghdr = zeroed();
        msg.msg_iov = &raw mut data;
        msg.msg_iovlen = 1;
        msg.msg_control = ancillary.as_mut_ptr().cast();
        msg.msg_controllen = libc::CMSG_SPACE(size_of::<RawFd>() as u32);
        if libc::recvmsg(socket.as_raw_fd(), &mut msg, 0) <= 0 {
            return Err(denied());
        }
        let header = libc::CMSG_FIRSTHDR(&msg);
        if header.is_null()
            || (*header).cmsg_level != libc::SOL_SOCKET
            || (*header).cmsg_type != libc::SCM_RIGHTS
            || (*header).cmsg_len != libc::CMSG_LEN(size_of::<RawFd>() as u32)
        {
            return Err(denied());
        }
        let fd = libc::CMSG_DATA(header).cast::<RawFd>().read_unaligned();
        if fd < 0 {
            return Err(denied());
        }
        // SCM_RIGHTS transferred a new descriptor. File closes it on every exit.
        let file = File::from_raw_fd(fd);
        if msg.msg_flags & libc::MSG_CTRUNC != 0
            || libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) < 0
            || libc::fcntl(fd, libc::F_GETFL) & libc::O_ACCMODE != libc::O_RDONLY
            || !file.metadata()?.is_dir()
        {
            return Err(denied());
        }
        Ok(file)
    }
}

pub fn open_readonly(path: &Path, control: &Control) -> io::Result<File> {
    control.check()?;
    let (reader, writer) = UnixStream::pair()?;
    let flags = libc::O_RDONLY | libc::O_NOFOLLOW_ANY | libc::O_DIRECTORY;
    let mut process = Command::new("/usr/libexec/authopen")
        .arg("-stdoutpipe")
        .arg("-o")
        .arg(flags.to_string())
        .arg(path)
        .stdin(Stdio::null())
        .stdout(Stdio::from(OwnedFd::from(writer)))
        .stderr(Stdio::null())
        .spawn()?;
    loop {
        if control.check().is_err() {
            let _ = process.kill();
            let _ = process.wait();
            return Err(Error::new(ErrorKind::Interrupted, "已取消扫描"));
        }
        if let Some(status) = process.try_wait()? {
            if !status.success() {
                return Err(denied());
            }
            break;
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    receive(&reader)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    fn pass_descriptor(file: &File) -> io::Result<File> {
        let (receiver, sender) = UnixStream::pair()?;
        let mut byte = 0u8;
        let mut data = libc::iovec {
            iov_base: (&raw mut byte).cast(),
            iov_len: 1,
        };
        let mut ancillary = [0usize; 8];
        // SAFETY: use a single live file descriptor, and aligned buffers sized
        // for the native ancillary header and one descriptor.
        unsafe {
            let mut msg: libc::msghdr = zeroed();
            msg.msg_iov = &raw mut data;
            msg.msg_iovlen = 1;
            msg.msg_control = ancillary.as_mut_ptr().cast();
            msg.msg_controllen = libc::CMSG_SPACE(size_of::<RawFd>() as u32);
            let header = libc::CMSG_FIRSTHDR(&msg);
            (*header).cmsg_level = libc::SOL_SOCKET;
            (*header).cmsg_type = libc::SCM_RIGHTS;
            (*header).cmsg_len = libc::CMSG_LEN(size_of::<RawFd>() as u32);
            libc::CMSG_DATA(header)
                .cast::<RawFd>()
                .write_unaligned(file.as_raw_fd());
            assert_eq!(libc::sendmsg(sender.as_raw_fd(), &msg, 0), 1);
        }
        receive(&receiver)
    }

    #[test]
    fn only_accepts_readonly_directory_descriptors_without_elevating() {
        let folder = tempfile::tempdir().unwrap();
        let directory = File::open(folder.path()).unwrap();
        assert!(
            pass_descriptor(&directory)
                .unwrap()
                .metadata()
                .unwrap()
                .is_dir()
        );
        let file = File::create(folder.path().join("file")).unwrap();
        assert!(pass_descriptor(&file).is_err());
        assert!(pass_descriptor(&File::open(folder.path().join("file")).unwrap()).is_err());
        let (receiver, mut sender) = UnixStream::pair().unwrap();
        sender.write_all(b"x").unwrap();
        assert!(receive(&receiver).is_err());
    }

    #[test]
    fn no_authorization_when_not_requested_or_after_cancel() {
        let normal = Control::default();
        assert!(!normal.may_authorize());
        let retry = Control::administrator_retry();
        assert!(retry.may_authorize());
        assert!(retry.claim_authorization());
        assert!(!retry.claim_authorization());
        assert!(!retry.may_authorize());
        retry.cancel();
        assert_eq!(
            open_readonly(Path::new("/"), &retry).unwrap_err().kind(),
            ErrorKind::Interrupted
        );
    }
}

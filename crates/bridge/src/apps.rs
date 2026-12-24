use super::TrashFn;
use serde::Deserialize;
use serde_json::{Value, json};
use std::ffi::{CString, c_char};
use std::path::PathBuf;
use uninstaller::{Policy, Service};

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "camelCase")]
pub enum Action {
    List,
    Begin,
    Inspect { paths: Vec<PathBuf>, policy: Policy },
    Dismiss,
    Move { ids: Vec<usize>, policy: Policy },
    Restore,
}

pub fn handle(
    service: &Service,
    job: u64,
    action: Action,
    trash: Option<TrashFn>,
) -> Result<Value, String> {
    match action {
        Action::List => Ok(json!(service.catalog()?)),
        Action::Begin => Ok(json!(service.begin())),
        Action::Inspect { paths, policy } => Ok(json!(&*service.inspect(job, paths, &policy)?)),
        Action::Dismiss => {
            service.dismiss(job);
            Ok(Value::Bool(true))
        }
        Action::Restore => Ok(json!(service.restore()?)),
        Action::Move { ids, policy } => {
            let callback = trash.ok_or("未连接系统废纸篓")?;
            let summary = service.remove(job, ids, &policy, |path| {
                let name =
                    CString::new(path.as_os_str().as_encoded_bytes()).map_err(|_| "路径无效")?;
                // For uninstall only, Swift returns the actual resulting Trash URL
                // in the buffer on success, and a localized error on failure.
                let mut output = [0 as c_char; 8192];
                // SAFETY: name and the writable buffer are valid for this synchronous callback.
                let success = unsafe { callback(name.as_ptr(), output.as_mut_ptr(), output.len()) };
                let bytes = output
                    .iter()
                    .take_while(|&&b| b != 0)
                    .map(|&b| b as u8)
                    .collect::<Vec<_>>();
                if success {
                    Ok(PathBuf::from(String::from_utf8(bytes).unwrap_or_default()))
                } else {
                    Err(String::from_utf8_lossy(&bytes).into_owned())
                }
            })?;
            Ok(json!(summary))
        }
    }
}

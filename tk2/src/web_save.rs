use serde_json::Value;
use std::{
    io::{self, Read, Write},
    process::{Command, Stdio},
};

fn validate(raw: &[u8]) -> io::Result<()> {
    let value: Value = serde_json::from_slice(raw)?;
    let field = |key| value.get(key).and_then(Value::as_str);
    let valid = match (
        field("session"),
        field("section"),
        field("option"),
        value.get("value").or(Some(&Value::Null)),
    ) {
        (Some(session), Some(section), Some(option), Some(setting)) => {
            session.len() == 32
                && session.bytes().all(|byte| byte.is_ascii_hexdigit())
                && session.bytes().any(|byte| byte != b'0')
                && !section.is_empty()
                && section.len() <= 128
                && section
                    .bytes()
                    .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-'))
                && matches!(option, "name" | "mac" | "mac2" | "node")
                && (setting.is_null()
                    || setting
                        .as_str()
                        .is_some_and(|text| text.len() <= 4096 && !text.contains('\0')))
        }
        _ => false,
    };
    if valid {
        Ok(())
    } else {
        Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Invalid binding edit",
        ))
    }
}

pub fn run() -> io::Result<()> {
    let mut raw = Vec::new();
    io::stdin().take(32800).read_to_end(&mut raw)?;
    if raw.len() >= 32800 {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "Binding edit too large",
        ));
    }
    validate(&raw)?;
    let mut child = Command::new("/usr/bin/lua")
        .arg("/usr/libexec/passwall-smart/stage-binding.lua")
        .stdin(Stdio::piped())
        .spawn()?;
    let written = child.stdin.take().expect("piped stdin").write_all(&raw);
    let status = child.wait()?;
    written?;
    if status.success() {
        Ok(())
    } else {
        Err(io::Error::other("UCI rejected the binding edit"))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn only_accepts_session_scoped_binding_fields() {
        let mut edit = serde_json::json!({
            "session":"abcdef123456abcdef123456abcdef12",
            "section":"cfg123",
            "option":"mac2",
            "value":null
        });
        assert!(validate(edit.to_string().as_bytes()).is_ok());
        edit["option"] = "preproxy_node".into();
        assert!(validate(edit.to_string().as_bytes()).is_err());
        edit["option"] = "mac".into();
        edit["session"] = "00000000000000000000000000000000".into();
        assert!(validate(edit.to_string().as_bytes()).is_err());
    }
}

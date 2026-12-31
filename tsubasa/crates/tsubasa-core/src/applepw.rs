//! Apple Passwords, spoken to directly: the Passwords app's browser helper
//! (`PasswordManagerBrowserExtensionHelper`, the native messaging host Apple's iCloud Passwords
//! extension uses) answers which logins a site has, gives the password for one, saves new ones and
//! offers one-time codes. macOS lets a browser holding Apple's web-browser entitlement start it.
//!
//! The view layer runs the helper and carries its messages (native messaging: a 32-bit length,
//! then JSON); this is the conversation. First a pairing: SRP-6a over the 3072-bit group with a
//! six-digit code macOS shows the person (`Event::NeedPin`), giving a session key; after that every
//! request and answer is sealed with it (AES-128-GCM, 16-byte IV). It matches Apple's extension
//! (its `SecretSession`) byte for byte: the tests check against vectors from that code.

use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::aes::Aes128;
use aes_gcm::{AesGcm, Nonce};
use base64::Engine;
use num_bigint::BigUint;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

type Gcm = AesGcm<Aes128, aes_gcm::aead::consts::U16>;

const N_HEX: &str = "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7EDEE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3BE39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF";
const G: u32 = 5;
/// The group's size in bytes (numbers are padded to it where SRP hashes them side by side).
const N_LEN: usize = 384;

fn n() -> BigUint { BigUint::parse_bytes(N_HEX.as_bytes(), 16).expect("the group") }
fn sha(parts: &[&[u8]]) -> [u8; 32] {
    let mut h = Sha256::new();
    for p in parts {
        h.update(p);
    }
    h.finalize().into()
}
fn padded(x: &BigUint) -> Vec<u8> {
    let b = x.to_bytes_be();
    let mut out = vec![0; N_LEN.saturating_sub(b.len())];
    out.extend_from_slice(&b);
    out
}
fn hex(b: &[u8]) -> String { b.iter().map(|x| format!("{x:02x}")).collect() }
/// Hex as the extension writes it (with or without 0x; an odd length is a number's).
fn unhex(s: &str) -> Option<Vec<u8>> {
    let s = s.trim().trim_start_matches("0x");
    let s = if s.len() % 2 == 1 { format!("0{s}") } else { s.to_string() };
    (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok()).collect()
}
fn b64() -> base64::engine::GeneralPurpose { base64::engine::general_purpose::STANDARD }

/// What went wrong talking to the helper.
#[derive(Clone, Debug, PartialEq)]
pub enum PwError {
    /// A message that isn't what the protocol says (or for another session).
    Invalid(&'static str),
    /// The helper's proof didn't match ours (a wrong code, or another key).
    Pairing,
    /// The helper refused (its error code: a wrong code, among others).
    Refused(i64),
    /// Sealing or opening failed.
    Crypto,
}

/// One pairing with the helper: the SRP client and, once paired, the session key.
pub struct Session {
    /// The session's id (`TID`), as bytes.
    i: Vec<u8>,
    a: BigUint,
    big_a: BigUint,
    /// Version 1: the RFC 5054 proof (M, HAMK); 0: the verifier, sealed.
    rfc: bool,
    /// The helper asked for base64 rather than hex.
    base64: bool,
    pin: String,
    key: Option<[u8; 16]>,
    hamk: Option<[u8; 32]>,
}

impl Session {
    /// A new pairing with fresh random numbers.
    pub fn new(rfc: bool, base64: bool) -> Session {
        let mut i = [0u8; 16];
        let mut a = [0u8; 32];
        getrandom::getrandom(&mut i).expect("random");
        getrandom::getrandom(&mut a).expect("random");
        Session::with(&i, &a, rfc, base64)
    }
    /// A pairing from given random numbers (tests).
    pub fn with(i: &[u8], a: &[u8], rfc: bool, base64: bool) -> Session {
        let i = BigUint::from_bytes_be(i).to_bytes_be();
        let a = BigUint::from_bytes_be(a);
        let big_a = BigUint::from(G).modpow(&a, &n());
        Session { i, a, big_a, rfc, base64, pin: String::new(), key: None, hamk: None }
    }
    pub fn paired(&self) -> bool { self.key.is_some() }
    fn bits(&self, b: &[u8], prefix: bool) -> String {
        if self.base64 {
            b64().encode(b)
        } else if prefix {
            format!("0x{}", hex(b))
        } else {
            hex(b)
        }
    }
    fn unbits(&self, s: &str) -> Option<Vec<u8>> { if self.base64 { b64().decode(s.trim()).ok() } else { unhex(s) } }
    fn tid(&self) -> String { self.bits(&self.i, true) }

    /// The first message: the session id and A (base64 of its JSON).
    pub fn initial_message(&self) -> String {
        let s = format!(
            r#"{{"TID":{},"MSG":0,"A":{},"VER":"1.0","PROTO":[0,1]}}"#,
            Value::from(self.tid()),
            Value::from(self.bits(&self.big_a.to_bytes_be(), true))
        );
        b64().encode(s)
    }

    /// The helper's salt and B, with the code the person typed: the proof (message 2), and the
    /// session key kept. With the RFC proof the key is only trusted after `finish`.
    pub fn answer(&mut self, msg1: &str, pin: &str) -> Result<String, PwError> {
        let m = parse_pake(msg1)?;
        self.check_tid(&m)?;
        if m.get("MSG").and_then(num) != Some(1) {
            return Err(PwError::Invalid("expected message 1"));
        }
        // As Apple's extension: the helper's PROTO, and the old verification when it names none.
        self.rfc = m.get("PROTO").and_then(num) == Some(1);
        let salt = m.get("s").and_then(Value::as_str).and_then(|s| self.unbits(s)).ok_or(PwError::Invalid("no salt"))?;
        let b = m.get("B").and_then(Value::as_str).and_then(|s| self.unbits(s)).map(|b| BigUint::from_bytes_be(&b)).ok_or(PwError::Invalid("no B"))?;
        let nn = n();
        if (&b % &nn) == BigUint::ZERO {
            return Err(PwError::Pairing);
        }
        self.pin = pin.to_string();
        let g = BigUint::from(G);
        let tid = self.tid();
        let x = BigUint::from_bytes_be(&sha(&[&salt, &sha(&[format!("{tid}:{pin}").as_bytes()])]));
        let v = g.modpow(&x, &nn);
        let u = BigUint::from_bytes_be(&sha(&[&padded(&self.big_a), &padded(&b)]));
        let k = BigUint::from_bytes_be(&sha(&[&nn.to_bytes_be(), &padded(&g)]));
        let kv = (k * &v) % &nn;
        let base = ((&b % &nn) + &nn - kv) % &nn;
        let s = base.modpow(&(&self.a + u * &x), &nn);
        let full = sha(&[&s.to_bytes_be()]);
        let mut key = [0u8; 16];
        key.copy_from_slice(&full[..16]);
        self.key = Some(key);
        let out = if self.rfc {
            let hn = sha(&[&nn.to_bytes_be()]);
            let hg = sha(&[&padded(&g)]);
            let x: Vec<u8> = hn.iter().zip(hg.iter()).map(|(a, b)| a ^ b).collect();
            let hi = sha(&[tid.as_bytes()]);
            let a_bytes = self.big_a.to_bytes_be();
            let m1 = sha(&[&x, &hi, &salt, &a_bytes, &b.to_bytes_be(), &full]);
            self.hamk = Some(sha(&[&a_bytes, &m1, &full]));
            format!(r#"{{"TID":{},"MSG":2,"M":{}}}"#, Value::from(tid), Value::from(self.bits(&m1, false)))
        } else {
            let plain = if self.base64 { v.to_bytes_be() } else { format!("0x{}", v.to_str_radix(16)).into_bytes() };
            let sealed = self.seal_bytes(&plain, None)?;
            format!(r#"{{"TID":{},"MSG":2,"v":{}}}"#, Value::from(tid), Value::from(self.bits(&sealed, false)))
        };
        Ok(b64().encode(out))
    }

    /// The helper's last word (message 3): with the RFC proof, its own proof must match ours.
    pub fn finish(&mut self, msg3: &str) -> Result<(), PwError> {
        let m = parse_pake(msg3)?;
        self.check_tid(&m)?;
        if m.get("MSG").and_then(num) != Some(3) {
            return Err(PwError::Invalid("expected message 3"));
        }
        if m.get("ErrCode").and_then(num) != Some(0) {
            self.key = None;
            return Err(PwError::Refused(m.get("ErrCode").and_then(num).unwrap_or(-1)));
        }
        if self.rfc && !m.get("HAMK").and_then(Value::as_str).and_then(|s| self.unbits(s)).is_some_and(|h| Some(h.as_slice()) == self.hamk.as_ref().map(|h| &h[..])) {
            self.key = None;
            return Err(PwError::Pairing);
        }
        Ok(())
    }

    /// Which proof this pairing uses (for the log): the RFC one, or the old sealed verifier.
    pub fn rfc(&self) -> bool { self.rfc }

    fn check_tid(&self, m: &Value) -> Result<(), PwError> {
        let tid = m.get("TID").and_then(Value::as_str).and_then(|s| self.unbits(s)).ok_or(PwError::Invalid("no TID"))?;
        if BigUint::from_bytes_be(&tid) != BigUint::from_bytes_be(&self.i) {
            return Err(PwError::Invalid("another session's message"));
        }
        Ok(())
    }

    fn seal_bytes(&self, plain: &[u8], iv: Option<[u8; 16]>) -> Result<Vec<u8>, PwError> {
        let key = self.key.ok_or(PwError::Crypto)?;
        let iv = iv.unwrap_or_else(|| {
            let mut b = [0u8; 16];
            getrandom::getrandom(&mut b).expect("random");
            b
        });
        let mut out = Gcm::new_from_slice(&key).map_err(|_| PwError::Crypto)?.encrypt(Nonce::from_slice(&iv), plain).map_err(|_| PwError::Crypto)?;
        out.extend_from_slice(&iv);
        Ok(out)
    }

    /// A request sealed for the helper (`SMSG`: the session id and the sealed text).
    pub fn seal(&self, text: &str) -> Result<String, PwError> { self.seal_with(text, None) }
    fn seal_with(&self, text: &str, iv: Option<[u8; 16]>) -> Result<String, PwError> {
        let sealed = self.seal_bytes(text.as_bytes(), iv)?;
        Ok(format!(r#"{{"TID":{},"SDATA":{}}}"#, Value::from(self.tid()), Value::from(self.bits(&sealed, false))))
    }

    /// The text of an answer the helper sealed (its IV first).
    pub fn open(&self, smsg: &Value) -> Result<String, PwError> {
        let owned;
        let m = match smsg {
            Value::String(s) => {
                owned = serde_json::from_str::<Value>(s).map_err(|_| PwError::Invalid("SMSG isn't JSON"))?;
                &owned
            }
            v => v,
        };
        self.check_tid(m)?;
        let data = m.get("SDATA").and_then(Value::as_str).and_then(|s| self.unbits(s)).ok_or(PwError::Invalid("no SDATA"))?;
        if data.len() < 32 {
            return Err(PwError::Invalid("SDATA too short"));
        }
        let key = self.key.ok_or(PwError::Crypto)?;
        let plain = Gcm::new_from_slice(&key).map_err(|_| PwError::Crypto)?.decrypt(Nonce::from_slice(&data[..16]), &data[16..]).map_err(|_| PwError::Crypto)?;
        String::from_utf8(plain).map_err(|_| PwError::Crypto)
    }
}

fn num(v: &Value) -> Option<i64> { v.as_i64().or_else(|| v.as_str().and_then(|s| s.parse().ok())) }
fn parse_pake(b: &str) -> Result<Value, PwError> {
    let raw = b64().decode(b.trim()).map_err(|_| PwError::Invalid("PAKE isn't base64"))?;
    serde_json::from_slice(&raw).map_err(|_| PwError::Invalid("PAKE isn't JSON"))
}

/// A login the Passwords app has for a site (no password: that's asked for separately).
#[derive(Clone, Debug, PartialEq)]
pub struct Login {
    pub user: String,
    /// The site as the Passwords app shows it (the domain it was saved for).
    pub site: String,
    pub title: String,
}

/// What the view layer should do or show.
#[derive(Clone, Debug, PartialEq)]
pub enum Event {
    /// The helper is there and ready to pair.
    Ready,
    /// macOS is showing the person a six-digit code: ask them for it (`ApplePasswords::pin`).
    NeedPin,
    /// Paired: requests go through now.
    Paired,
    /// The code was wrong, or pairing failed (why, for the log): ask again.
    PinRejected(String),
    /// The logins the Passwords app has for `host` (empty: none). `never`: the person chose
    /// never to save passwords for this site.
    Logins { host: String, logins: Vec<Login>, never: bool, auth: bool },
    /// The password for `user` on `host`, to fill.
    Password { host: String, user: String, password: String },
    /// A save went through (or the helper took it).
    Saved { host: String, user: String },
    /// Passwords is off, or the person must sign in to iCloud again.
    Unavailable(&'static str),
    /// One-time codes for a page: from Passwords (`source` "totp", for `domain`), Messages or Mail.
    /// Passwords' own may come without the code itself, only whose it is: `current_code` gets it
    /// (`auth`: for Touch ID).
    Codes { codes: Vec<Code>, auth: bool },
    /// The codes as they are now, asked for with `current_code`.
    CurrentCode { codes: Vec<Code> },
    /// The helper answered a request with an error (its status, for the log).
    Failed { cmd: i64, status: i64 },
}

/// A one-time code the helper offers.
#[derive(Clone, Debug, PartialEq)]
pub struct Code {
    pub code: String,
    pub source: String,
    pub domain: String,
    pub user: String,
}

/// The conversation with the helper: requests to send (JSON, for native messaging) and events from
/// its answers. Requests made before pairing wait for it.
#[derive(Default)]
pub struct ApplePasswords {
    session: Option<Session>,
    /// The helper answered hello (pairing waits for what it can do).
    ready: bool,
    rfc: bool,
    base64: bool,
    msg1: Option<String>,
    pending: Vec<Value>,
    /// Pairing asked for before the helper said hello.
    want_pair: bool,
    /// Saves sent, so their answers can be told apart (the helper doesn't repeat them).
    saving: Vec<(String, String)>,
    /// Requests sent and not answered yet: command, its id (`tabId`) and site. The helper's answers
    /// don't name the site; they come in the order asked.
    asked: std::collections::VecDeque<(i64, i64, String)>,
    next_id: i64,
}

impl ApplePasswords {
    /// The first message: hello (the helper answers with what it can do).
    pub fn start(&mut self) -> Vec<String> { vec![json!({"cmd": 14}).to_string()] }

    fn pair(&mut self) -> Vec<String> {
        let s = Session::new(self.rfc, self.base64);
        let msg = json!({"QID": "m0", "PAKE": s.initial_message(), "HSTBRSR": "Tsubasa"}).to_string();
        self.session = Some(s);
        self.msg1 = None;
        vec![json!({"cmd": 2, "msg": msg}).to_string()]
    }

    pub fn paired(&self) -> bool { self.session.as_ref().is_some_and(|s| s.paired()) && self.msg1.is_none() }

    /// Starts pairing now (the helper shows its code), unless it's paired or pairing already.
    pub fn pair_now(&mut self) -> Vec<String> {
        if self.paired() || self.session.is_some() {
            return vec![];
        }
        if !self.ready {
            self.want_pair = true;
            return vec![];
        }
        self.pair()
    }

    /// The code the person typed.
    pub fn pin(&mut self, pin: &str) -> (Vec<String>, Vec<Event>) {
        let (Some(s), Some(m1)) = (self.session.as_mut(), self.msg1.clone()) else { return (vec![], vec![]) };
        match s.answer(&m1, pin.trim()) {
            Ok(m2) => (vec![json!({"cmd": 2, "msg": json!({"QID": "m2", "PAKE": m2}).to_string()}).to_string()], vec![]),
            Err(e) => (self.pair(), vec![Event::PinRejected(format!("{e:?}"))]),
        }
    }

    /// The person closed the code prompt.
    pub fn cancel_pin(&mut self) -> Vec<String> {
        self.msg1 = None;
        self.session = None;
        vec![json!({"cmd": 19}).to_string()]
    }

    fn request(&mut self, cmd: u32, qid: &str, body: Value, extra: Value) -> Vec<String> {
        self.next_id += 1;
        let site = extra.get("url").and_then(Value::as_str).unwrap_or("").to_string();
        if matches!(cmd, 4 | 5 | 16 | 17) {
            self.asked.push_back((i64::from(cmd), self.next_id, site));
            // Never answered (the helper went quiet on some): the oldest go.
            while self.asked.len() > 64 {
                self.asked.pop_front();
            }
        }
        let mut m = json!({"cmd": cmd, "tabId": self.next_id, "frameId": 0});
        if let (Some(o), Value::Object(x)) = (m.as_object_mut(), extra) {
            o.extend(x);
        }
        m["payload"] = json!({"QID": qid, "SMSG": body});
        if !self.paired() {
            self.pending.push(m);
            return if self.ready && self.session.is_none() { self.pair() } else { vec![] };
        }
        self.seal_out(m).into_iter().collect()
    }

    fn seal_out(&self, mut m: Value) -> Option<String> {
        let s = self.session.as_ref()?;
        let body = m["payload"]["SMSG"].to_string();
        let smsg = s.seal(&body).ok()?;
        m["payload"]["SMSG"] = Value::String(smsg);
        let payload = m["payload"].to_string();
        m["payload"] = Value::String(payload);
        Some(m.to_string())
    }

    /// The logins saved for `host` (a site's host, with :port if it has one).
    pub fn logins(&mut self, host: &str) -> Vec<String> {
        self.request(4, "CmdGetLoginNames4URL", json!({"ACT": 5, "URL": host}), json!({"url": host}))
    }

    /// The password for `user` on `site` (a login's site, as `logins` gave it).
    pub fn password(&mut self, site: &str, user: &str) -> Vec<String> {
        self.request(5, "CmdGetPassword4LoginName", json!({"ACT": 2, "URL": site, "USR": user}), json!({"url": site}))
    }

    /// Opens the Passwords app at a site's logins (`new`: at a new password for it). No pairing
    /// needed.
    pub fn open_passwords(&mut self, host: &str, new: bool) -> Vec<String> {
        let mut m = json!({"cmd": 13});
        if !host.is_empty() {
            let url = format!("https://{host}");
            m[if new { "newPasswordWithSuggestedURL" } else { "searchQueryURL" }] = Value::String(url);
        }
        vec![m.to_string()]
    }

    /// One-time codes for the page at `url` (from Passwords, Messages or Mail).
    pub fn one_time_codes(&mut self, url: &str) -> Vec<String> {
        self.request(16, "CmdGetOneTimeCodes", json!({"ACT": 5, "TYPE": "oneTimeCodes", "frameURLs": [url]}), json!({}))
    }

    /// Passwords' verification code for the page at `url` as it is now, to fill (once the person has
    /// picked it: macOS may ask for Touch ID).
    pub fn current_code(&mut self, url: &str, user: &str) -> Vec<String> {
        let mut body = json!({"ACT": 2, "TYPE": "oneTimeCodes", "frameURLs": [url]});
        if !user.is_empty() {
            body["username"] = Value::String(user.to_string());
        }
        self.request(17, "CmdDidFillOneTimeCode", body, json!({}))
    }

    /// Saves a login for `host` (a new one, or a new password for one there).
    pub fn save(&mut self, host: &str, user: &str, password: &str) -> Vec<String> {
        self.saving.push((host.to_string(), user.to_string()));
        self.request(
            6,
            "CmdSetPassword4LoginName_URL",
            json!({"ACT": 4, "URL": "", "USR": "", "PWD": "", "NURL": host, "NUSR": user, "NPWD": password}),
            json!({}),
        )
    }

    /// The site a request was for, as its answer comes: by its id if the helper repeats it, else
    /// the oldest of that command still waiting (answers come in order).
    fn answered(&mut self, cmd: i64, m: &Value) -> String {
        let id = m.get("tabId").and_then(num);
        let at = id
            .and_then(|id| self.asked.iter().position(|(c, i, _)| *c == cmd && *i == id))
            .or_else(|| self.asked.iter().position(|(c, _, _)| *c == cmd));
        let site = at.and_then(|i| self.asked.remove(i)).map(|(_, _, s)| s).unwrap_or_default();
        m.get("url").and_then(Value::as_str).filter(|u| !u.is_empty()).map_or(site, str::to_string)
    }

    /// One message from the helper: what to send back, and what happened.
    pub fn receive(&mut self, text: &str) -> (Vec<String>, Vec<Event>) {
        let Ok(m) = serde_json::from_str::<Value>(text) else { return (vec![], vec![]) };
        let cmd = m.get("cmd").and_then(num).unwrap_or(-1);
        let payload = match m.get("payload") {
            Some(Value::String(s)) => serde_json::from_str(s).unwrap_or(Value::Null),
            Some(v) => v.clone(),
            None => Value::Null,
        };
        match cmd {
            14 => {
                let caps = m.get("capabilities").cloned().unwrap_or(Value::Null);
                self.rfc = caps.get("secretSessionVersion").and_then(num) == Some(1);
                self.base64 = caps.get("shouldUseBase64").and_then(Value::as_bool).unwrap_or(false);
                self.ready = true;
                let mut out = vec![];
                if (self.want_pair || !self.pending.is_empty()) && self.session.is_none() {
                    out = self.pair();
                }
                self.want_pair = false;
                (out, vec![Event::Ready])
            }
            2 => match payload.get("QID").and_then(Value::as_str) {
                Some("m0") => {
                    self.msg1 = payload.get("PAKE").and_then(Value::as_str).map(str::to_string);
                    (vec![], if self.msg1.is_some() { vec![Event::NeedPin] } else { vec![] })
                }
                Some("m2") => {
                    let pake = payload.get("PAKE").and_then(Value::as_str).unwrap_or("");
                    let done = self.session.as_mut().map(|s| s.finish(pake));
                    if let Some(Ok(())) = done {
                        self.msg1 = None;
                        let waiting = std::mem::take(&mut self.pending);
                        let out = waiting.into_iter().filter_map(|m| self.seal_out(m)).collect();
                        (out, vec![Event::Paired])
                    } else {
                        let why = match done {
                            Some(Err(e)) => format!("{e:?}"),
                            _ => "no pairing".into(),
                        };
                        let out = self.pair();
                        (out, vec![Event::PinRejected(why)])
                    }
                }
                _ => (vec![], vec![]),
            },
            9 => {
                self.session = None;
                self.pending.clear();
                (vec![], vec![Event::Unavailable("Passwords is turned off on this Mac")])
            }
            10 => {
                self.session = None;
                self.pending.clear();
                (vec![], vec![Event::Unavailable("Sign in to iCloud again to use your passwords")])
            }
            16 | 17 => {
                self.answered(cmd, &m);
                let Some(text) = self.session.as_ref().and_then(|s| s.open(payload.get("SMSG").unwrap_or(&Value::Null)).ok()) else { return (vec![], vec![]) };
                let Ok(r) = serde_json::from_str::<Value>(&text) else { return (vec![], vec![]) };
                let status = r.get("STATUS").and_then(num).unwrap_or(0);
                if status != 0 && status != 3 {
                    return (vec![], vec![Event::Failed { cmd, status }]);
                }
                let s = |e: &Value, k: &str| e.get(k).and_then(Value::as_str).unwrap_or("").to_string();
                let codes: Vec<Code> = entries(&r)
                    .iter()
                    .map(|e| Code { code: s(e, "code"), source: s(e, "source"), domain: s(e, "domain"), user: s(e, "username") })
                    .filter(|c| !c.code.is_empty() || (cmd == 16 && c.source == "totp"))
                    .collect();
                let auth = r.get("RequiresUserAuthenticationToFill").and_then(Value::as_bool).unwrap_or(false);
                (vec![], vec![if cmd == 16 { Event::Codes { codes, auth } } else { Event::CurrentCode { codes } }])
            }
            4 | 5 => {
                let host = self.answered(cmd, &m);
                let Some(text) = self.session.as_ref().and_then(|s| s.open(payload.get("SMSG").unwrap_or(&Value::Null)).ok()) else { return (vec![], vec![]) };
                let Ok(r) = serde_json::from_str::<Value>(&text) else { return (vec![], vec![]) };
                let status = r.get("STATUS").and_then(num).unwrap_or(0);
                if status != 0 && status != 3 {
                    return (vec![], vec![Event::Failed { cmd, status }]);
                }
                let entries = entries(&r);
                if cmd == 4 {
                    let never = entries.iter().any(|e| e.get("USR").and_then(Value::as_str) == Some("Passwords\u{a0}not\u{a0}saved"));
                    let logins = entries
                        .iter()
                        .filter(|e| e.get("USR").and_then(Value::as_str) != Some("Passwords\u{a0}not\u{a0}saved"))
                        .map(|e| Login {
                            user: e.get("USR").and_then(Value::as_str).unwrap_or("").to_string(),
                            site: e.get("sites").and_then(|s| s.get(0)).and_then(Value::as_str).unwrap_or(&host).to_string(),
                            title: e.get("customTitle").and_then(Value::as_str).unwrap_or("").to_string(),
                        })
                        .collect();
                    let auth = r.get("RequiresUserAuthenticationToFill").and_then(Value::as_bool).unwrap_or(false);
                    (vec![], vec![Event::Logins { host, logins, never, auth }])
                } else {
                    let found = entries.iter().find(|e| e.get("sites").and_then(Value::as_array).is_some_and(|s| s.iter().any(|x| x.as_str() == Some(&host))));
                    let found = found.or(entries.first());
                    match found {
                        Some(e) => (
                            vec![],
                            vec![Event::Password {
                                host,
                                user: e.get("USR").and_then(Value::as_str).unwrap_or("").to_string(),
                                password: e.get("PWD").and_then(Value::as_str).unwrap_or("").to_string(),
                            }],
                        ),
                        None => (vec![], vec![]),
                    }
                }
            }
            6 => {
                if self.saving.is_empty() {
                    return (vec![], vec![]);
                }
                let (host, user) = self.saving.remove(0);
                (vec![], vec![Event::Saved { host, user }])
            }
            _ => (vec![], vec![]),
        }
    }
}

/// The entries of an answer: `Entries`, or older helpers' `Entry_0`, `Entry_1`… keys.
fn entries(r: &Value) -> Vec<Value> {
    if let Some(e) = r.get("Entries").and_then(Value::as_array) {
        return e.clone();
    }
    let Some(o) = r.as_object() else { return vec![] };
    let mut keys: Vec<&String> = o.keys().filter(|k| k.contains("Entry_")).collect();
    keys.sort();
    keys.into_iter().filter_map(|k| o.get(k).cloned()).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// From Apple's extension (its SecretSession, run with fixed random numbers against a helper
    /// stand-in): I = 0x11111111…44444444, a = 0x0a0b0c0d0101…07070707, PIN 123456.
    const I: [u8; 16] = [0x11, 0x11, 0x11, 0x11, 0x22, 0x22, 0x22, 0x22, 0x33, 0x33, 0x33, 0x33, 0x44, 0x44, 0x44, 0x44];
    fn a() -> Vec<u8> { unhex("0a0b0c0d01010101020202020303030304040404050505050606060607070707").unwrap() }

    /// What we sealed, opened again (our IV comes last).
    fn ours(s: &Session, smsg: &Value) -> Value {
        let m: Value = serde_json::from_str(smsg.as_str().unwrap()).unwrap();
        let data = unhex(m["SDATA"].as_str().unwrap()).unwrap();
        let (body, iv) = data.split_at(data.len() - 16);
        let plain = Gcm::new_from_slice(&s.key.unwrap()).unwrap().decrypt(Nonce::from_slice(iv), body).unwrap();
        serde_json::from_slice(&plain).unwrap()
    }

    fn vectors() -> Value { serde_json::from_str(include_str!("../tests/applepw_vectors.json")).unwrap() }

    #[test]
    fn pairs_and_seals_as_apples_extension_does() {
        let v = vectors();
        for (label, rfc, base64) in [("rfc", true, false), ("old", false, false), ("rfc64", true, true), ("old64", false, true)] {
            let t = &v[label];
            let mut s = Session::with(&I, &a(), rfc, base64);
            assert_eq!(s.initial_message(), t["m0"].as_str().unwrap(), "{label} m0");
            if rfc {
                assert_eq!(s.answer(t["msg1"].as_str().unwrap(), "123456").unwrap(), t["m2"].as_str().unwrap(), "{label} m2");
            } else {
                // The sealed verifier's IV comes last; Apple's was 0x99999999 88888888 77777777 66666666.
                s.answer(t["msg1"].as_str().unwrap(), "123456").unwrap();
                let pake: Value = serde_json::from_slice(&b64().decode(t["m2"].as_str().unwrap()).unwrap()).unwrap();
                let theirs = s.unbits(pake["v"].as_str().unwrap()).unwrap();
                let iv: [u8; 16] = theirs[theirs.len() - 16..].try_into().unwrap();
                let x = sha(&[&unhex("a1b2c3d4e5f60718293a4b5c6d7e8f90").unwrap(), &sha(&[format!("{}:123456", s.tid()).as_bytes()])]);
                let v = BigUint::from(G).modpow(&BigUint::from_bytes_be(&x), &n());
                let plain = if base64 { v.to_bytes_be() } else { format!("0x{}", v.to_str_radix(16)).into_bytes() };
                assert_eq!(s.seal_bytes(&plain, Some(iv)).unwrap(), theirs, "{label} v");
            }
            assert_eq!(hex(&s.key.unwrap()), t["key"].as_str().unwrap(), "{label} key");
            if rfc {
                s.finish(t["msg3"].as_str().unwrap()).unwrap();
            }
            let iv: [u8; 16] = unhex("0123456789abcdef0badf00ddeadbeef").unwrap().try_into().unwrap();
            assert_eq!(s.seal_with(r#"{"ACT":5,"URL":"example.com"}"#, Some(iv)).unwrap(), t["smsg"].as_str().unwrap(), "{label} smsg");
            assert_eq!(s.open(&Value::String(t["reply"].as_str().unwrap().into())).unwrap(), t["replyText"].as_str().unwrap());
        }
    }

    #[test]
    fn a_helper_naming_no_protocol_gets_the_old_proof() {
        // As Apple's extension: no PROTO in message 1 means the sealed verifier, whatever hello said.
        let tid = "0x11111111222222223333333344444444";
        let msg1 = b64().encode(json!({"TID": tid, "MSG": 1, "s": "a1b2c3d4", "B": "1234567"}).to_string());
        let mut s = Session::with(&I, &a(), true, false);
        let m2: Value = serde_json::from_slice(&b64().decode(s.answer(&msg1, "123456").unwrap()).unwrap()).unwrap();
        assert!(m2.get("v").is_some() && m2.get("M").is_none());
        assert!(!s.rfc());
        // A refusal says the helper's error code.
        let msg3 = b64().encode(json!({"TID": tid, "MSG": 3, "ErrCode": 7}).to_string());
        assert_eq!(s.finish(&msg3), Err(PwError::Refused(7)));
    }

    #[test]
    fn pairing_asked_for_before_hello_starts_after_it() {
        let mut p = ApplePasswords::default();
        p.start();
        assert!(p.pair_now().is_empty());
        let (out, _) = p.receive(r#"{"cmd":14,"capabilities":{"secretSessionVersion":1}}"#);
        let m: Value = serde_json::from_str(&out[0]).unwrap();
        assert_eq!(m["cmd"], 2);
        // Once pairing is under way, asking again sends nothing more.
        assert!(p.pair_now().is_empty());
    }

    #[test]
    fn a_wrong_code_or_a_forged_proof_is_refused() {
        let v = vectors();
        let t = &v["rfc"];
        let mut s = Session::with(&I, &a(), true, false);
        s.answer(t["msg1"].as_str().unwrap(), "000000").unwrap();
        // The helper's proof is for 123456: ours (for 000000) doesn't match.
        assert_eq!(s.finish(t["msg3"].as_str().unwrap()), Err(PwError::Pairing));
        assert!(!s.paired());
        // A message for another session.
        let mut other = Session::with(&[9; 16], &a(), true, false);
        assert!(matches!(other.answer(t["msg1"].as_str().unwrap(), "123456"), Err(PwError::Invalid(_))));
    }

    #[test]
    fn requests_wait_for_pairing_then_go_sealed() {
        let mut p = ApplePasswords::default();
        assert_eq!(p.start(), vec![r#"{"cmd":14}"#.to_string()]);
        // A request before hello's answer waits; hello's answer starts pairing for it.
        assert!(p.logins("example.com").is_empty());
        let (out, ev) = p.receive(r#"{"cmd":14,"capabilities":{"secretSessionVersion":1,"shouldUseBase64":false}}"#);
        assert_eq!(ev, vec![Event::Ready]);
        let m: Value = serde_json::from_str(&out[0]).unwrap();
        assert_eq!(m["cmd"], 2);
        let msg: Value = serde_json::from_str(m["msg"].as_str().unwrap()).unwrap();
        assert_eq!(msg["QID"], "m0");
        // The helper's salt and B, then the code: our proof goes back.
        let tid = p.session.as_ref().unwrap().tid();
        let msg1 = b64().encode(json!({"TID": tid, "MSG": 1, "s": "a1b2", "B": "1234567", "PROTO": 1}).to_string());
        let (_, ev) = p.receive(&json!({"cmd": 2, "payload": {"QID": "m0", "PAKE": msg1}}).to_string());
        assert_eq!(ev, vec![Event::NeedPin]);
        let (out, _) = p.pin("123456");
        let m: Value = serde_json::from_str(&out[0]).unwrap();
        assert_eq!(serde_json::from_str::<Value>(m["msg"].as_str().unwrap()).unwrap()["QID"], "m2");
        // A wrong proof back from the helper: pairing starts again.
        let msg3 = b64().encode(json!({"TID": tid, "MSG": 3, "ErrCode": 0, "HAMK": "00"}).to_string());
        let (out, ev) = p.receive(&json!({"cmd": 2, "payload": {"QID": "m2", "PAKE": msg3}}).to_string());
        assert!(matches!(ev.as_slice(), [Event::PinRejected(_)]));
        assert_eq!(out.len(), 1);
        assert!(!p.paired());
    }

    #[test]
    fn answers_become_logins_and_passwords() {
        let v = vectors();
        let t = &v["rfc"];
        let mut p = ApplePasswords::default();
        let mut s = Session::with(&I, &a(), true, false);
        s.answer(t["msg1"].as_str().unwrap(), "123456").unwrap();
        s.finish(t["msg3"].as_str().unwrap()).unwrap();
        p.session = Some(s);
        assert!(p.paired());
        let out = p.logins("example.com");
        let m: Value = serde_json::from_str(&out[0]).unwrap();
        assert_eq!((m["cmd"].as_i64(), m["url"].as_str()), (Some(4), Some("example.com")));
        let payload: Value = serde_json::from_str(m["payload"].as_str().unwrap()).unwrap();
        assert_eq!(payload["QID"], "CmdGetLoginNames4URL");
        assert_eq!(ours(p.session.as_ref().unwrap(), &payload["SMSG"]), json!({"ACT": 5, "URL": "example.com"}));
        // The helper's answer (sealed as in the vectors).
        // As the real helper: no url in its answer (it's the one asked for).
        let reply = json!({"cmd": 4, "payload": {"QID": "CmdGetLoginNames4URL", "SMSG": t["reply"]}});
        let (_, ev) = p.receive(&reply.to_string());
        assert_eq!(
            ev,
            vec![Event::Logins {
                host: "example.com".into(),
                logins: vec![Login { user: "ana@example.com".into(), site: "example.com".into(), title: String::new() }],
                never: false,
                auth: false
            }]
        );
        p.password("example.com", "ana@example.com");
        let reply = json!({"cmd": 5, "payload": {"QID": "CmdGetPassword4LoginName", "SMSG": t["reply"]}});
        let (_, ev) = p.receive(&reply.to_string());
        assert_eq!(ev, vec![Event::Password { host: "example.com".into(), user: "ana@example.com".into(), password: "Not Included".into() }]);
        // A save: sealed with the new login in N* fields.
        let out = p.save("example.com", "ana@example.com", "s3cret");
        let m: Value = serde_json::from_str(&out[0]).unwrap();
        let payload: Value = serde_json::from_str(m["payload"].as_str().unwrap()).unwrap();
        let body = ours(p.session.as_ref().unwrap(), &payload["SMSG"]);
        assert_eq!(body["ACT"], 4);
        assert_eq!((body["NURL"].as_str(), body["NUSR"].as_str(), body["NPWD"].as_str()), (Some("example.com"), Some("ana@example.com"), Some("s3cret")));
        let (_, ev) = p.receive(r#"{"cmd":6}"#);
        assert_eq!(ev, vec![Event::Saved { host: "example.com".into(), user: "ana@example.com".into() }]);
    }

    #[test]
    fn verification_codes_are_listed_without_the_code_then_asked_for() {
        let v = vectors();
        let t = &v["rfc"];
        let mut p = ApplePasswords::default();
        let mut s = Session::with(&I, &a(), true, false);
        s.answer(t["msg1"].as_str().unwrap(), "123456").unwrap();
        s.finish(t["msg3"].as_str().unwrap()).unwrap();
        p.session = Some(s);
        // As the helper seals: its IV first.
        let reply = |p: &ApplePasswords, cmd: i64, r: Value| {
            let s = p.session.as_ref().unwrap();
            let sealed = s.seal_bytes(r.to_string().as_bytes(), Some([7; 16])).unwrap();
            let (body, iv) = sealed.split_at(sealed.len() - 16);
            let data = s.bits(&[iv, body].concat(), false);
            json!({"cmd": cmd, "payload": {"SMSG": {"TID": s.tid(), "SDATA": data}}}).to_string()
        };
        let sent = |p: &ApplePasswords, out: &[String]| {
            let m: Value = serde_json::from_str(&out[0]).unwrap();
            let payload: Value = serde_json::from_str(m["payload"].as_str().unwrap()).unwrap();
            (m["cmd"].as_i64().unwrap(), payload["QID"].as_str().unwrap().to_string(), ours(p.session.as_ref().unwrap(), &payload["SMSG"]))
        };
        let code = |code: &str, source: &str| Code { code: code.into(), source: source.into(), domain: "github.com".into(), user: "ana".into() };
        let url = "https://github.com/sessions/two-factor/app";

        let out = p.one_time_codes(url);
        assert_eq!(sent(&p, &out), (16, "CmdGetOneTimeCodes".into(), json!({"ACT": 5, "TYPE": "oneTimeCodes", "frameURLs": [url]})));
        // Passwords' own says whose it is, not what it is; one from Messages without its code is no use.
        let m = reply(&p, 16, json!({"STATUS": 0, "RequiresUserAuthenticationToFill": true, "Entries": [
            {"source": "totp", "domain": "github.com", "username": "ana"}, {"source": "sms"}]}));
        assert_eq!(p.receive(&m).1, vec![Event::Codes { codes: vec![code("", "totp")], auth: true }]);

        let out = p.current_code(url, "ana");
        assert_eq!(sent(&p, &out), (17, "CmdDidFillOneTimeCode".into(), json!({"ACT": 2, "TYPE": "oneTimeCodes", "frameURLs": [url], "username": "ana"})));
        let m = reply(&p, 17, json!({"STATUS": 0, "Entries": [{"source": "totp", "domain": "github.com", "username": "ana", "code": "123456"}]}));
        assert_eq!(p.receive(&m).1, vec![Event::CurrentCode { codes: vec![code("123456", "totp")] }]);
        // Not let (no Touch ID), or none.
        let m = reply(&p, 17, json!({"STATUS": 1}));
        assert_eq!(p.receive(&m).1, vec![Event::Failed { cmd: 17, status: 1 }]);
        let m = reply(&p, 16, json!({"STATUS": 3}));
        assert_eq!(p.receive(&m).1, vec![Event::Codes { codes: vec![], auth: false }]);
    }
}

// The C ABI below takes the view layer's pointers, as ffi.rs does.
// --- C ABI: the view layer runs the helper and carries messages; each call answers with JSON
// {"send": [messages for the helper], "events": [what happened]}, valid until the next call. ---

pub struct TsubasaApplePasswords {
    p: ApplePasswords,
    last: std::ffi::CString,
}

fn event_json(e: &Event) -> Value {
    let list = |codes: &[Code]| codes.iter().map(|c| json!({"code": c.code, "source": c.source, "domain": c.domain, "user": c.user})).collect::<Vec<_>>();
    match e {
        Event::Ready => json!({"kind": "ready"}),
        Event::NeedPin => json!({"kind": "need-pin"}),
        Event::Paired => json!({"kind": "paired"}),
        Event::PinRejected(why) => json!({"kind": "pin-rejected", "why": why}),
        Event::Logins { host, logins, never, auth } => json!({
            "kind": "logins", "host": host, "never": never, "auth": auth, "count": logins.len(),
            "logins": logins.iter().map(|l| json!({"user": l.user, "site": l.site, "title": l.title})).collect::<Vec<_>>(),
        }),
        Event::Password { host, user, password } => json!({"kind": "password", "host": host, "user": user, "password": password}),
        Event::Saved { host, user } => json!({"kind": "saved", "host": host, "user": user}),
        Event::Unavailable(why) => json!({"kind": "unavailable", "why": why}),
        Event::Codes { codes, auth } => json!({"kind": "codes", "auth": auth, "count": codes.len(), "codes": list(codes)}),
        Event::CurrentCode { codes } => json!({"kind": "current-code", "count": codes.len(), "codes": list(codes)}),
        Event::Failed { cmd, status } => json!({"kind": "failed", "cmd": cmd, "status": status}),
    }
}

#[allow(clippy::not_unsafe_ptr_arg_deref)]
fn answer(p: *mut TsubasaApplePasswords, f: impl FnOnce(&mut ApplePasswords) -> (Vec<String>, Vec<Event>)) -> *const std::ffi::c_char {
    // SAFETY: a pointer from tsubasa_applepw_new, used on one thread.
    let Some(t) = (unsafe { p.as_mut() }) else { return std::ptr::null() };
    let (send, events) = f(&mut t.p);
    let v = json!({"send": send, "events": events.iter().map(event_json).collect::<Vec<_>>()});
    t.last = std::ffi::CString::new(v.to_string()).unwrap_or_default();
    t.last.as_ptr()
}

fn text<'a>(s: *const std::ffi::c_char) -> &'a str {
    if s.is_null() {
        return "";
    }
    // SAFETY: a NUL-terminated string from the caller, alive for the call.
    unsafe { std::ffi::CStr::from_ptr(s) }.to_str().unwrap_or("")
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_new() -> *mut TsubasaApplePasswords {
    Box::into_raw(Box::new(TsubasaApplePasswords { p: ApplePasswords::default(), last: std::ffi::CString::default() }))
}

#[unsafe(no_mangle)]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn tsubasa_applepw_free(p: *mut TsubasaApplePasswords) {
    if !p.is_null() {
        // SAFETY: from tsubasa_applepw_new, freed once.
        drop(unsafe { Box::from_raw(p) });
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_start(p: *mut TsubasaApplePasswords) -> *const std::ffi::c_char { answer(p, |a| (a.start(), vec![])) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_receive(p: *mut TsubasaApplePasswords, message: *const std::ffi::c_char) -> *const std::ffi::c_char {
    let m = text(message).to_string();
    answer(p, |a| a.receive(&m))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_pin(p: *mut TsubasaApplePasswords, pin: *const std::ffi::c_char) -> *const std::ffi::c_char {
    let pin = text(pin).to_string();
    answer(p, |a| a.pin(&pin))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_pair(p: *mut TsubasaApplePasswords) -> *const std::ffi::c_char { answer(p, |a| (a.pair_now(), vec![])) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_open(p: *mut TsubasaApplePasswords, host: *const std::ffi::c_char, new: u32) -> *const std::ffi::c_char {
    let h = text(host).to_string();
    answer(p, |a| (a.open_passwords(&h, new != 0), vec![]))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_codes(p: *mut TsubasaApplePasswords, url: *const std::ffi::c_char) -> *const std::ffi::c_char {
    let u = text(url).to_string();
    answer(p, |a| (a.one_time_codes(&u), vec![]))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_current_code(p: *mut TsubasaApplePasswords, url: *const std::ffi::c_char, user: *const std::ffi::c_char) -> *const std::ffi::c_char {
    let (u, who) = (text(url).to_string(), text(user).to_string());
    answer(p, |a| (a.current_code(&u, &who), vec![]))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_cancel_pin(p: *mut TsubasaApplePasswords) -> *const std::ffi::c_char { answer(p, |a| (a.cancel_pin(), vec![])) }

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_logins(p: *mut TsubasaApplePasswords, host: *const std::ffi::c_char) -> *const std::ffi::c_char {
    let h = text(host).to_string();
    answer(p, |a| (a.logins(&h), vec![]))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_password(p: *mut TsubasaApplePasswords, site: *const std::ffi::c_char, user: *const std::ffi::c_char) -> *const std::ffi::c_char {
    let (s, u) = (text(site).to_string(), text(user).to_string());
    answer(p, |a| (a.password(&s, &u), vec![]))
}

#[unsafe(no_mangle)]
pub extern "C" fn tsubasa_applepw_save(
    p: *mut TsubasaApplePasswords,
    host: *const std::ffi::c_char,
    user: *const std::ffi::c_char,
    password: *const std::ffi::c_char,
) -> *const std::ffi::c_char {
    let (h, u, w) = (text(host).to_string(), text(user).to_string(), text(password).to_string());
    answer(p, |a| (a.save(&h, &u, &w), vec![]))
}

#[unsafe(no_mangle)]
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub extern "C" fn tsubasa_applepw_paired(p: *mut TsubasaApplePasswords) -> u32 {
    // SAFETY: a pointer from tsubasa_applepw_new.
    unsafe { p.as_ref() }.map_or(0, |t| u32::from(t.p.paired()))
}

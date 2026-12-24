// Runs in a page before its own scripts, after hide-passkeys.js: the page's passkey calls go to Valerie, which asks your
// phone (passwords.phone_passkeys, src/passkeys_ui.rs). Frames keep what hide-passkeys.js gave them.
(() => {
  const handler = (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.ipc) || window.ipc; // Chromium has only the last
  const proto = window.CredentialsContainer && CredentialsContainer.prototype;
  if (window.top !== window || !window.isSecureContext || !handler || !proto) return;
  const send = handler.postMessage.bind(handler), stringify = JSON.stringify, isArray = Array.isArray, keysOf = Object.keys;
  const toB64 = btoa, fromB64 = atob, random = crypto.getRandomValues.bind(crypto);
  // Not JSON.stringify of an object: a page's toJSON would change it.
  const json = (v) => v === undefined || v === null ? "null" : isArray(v) ? "[" + v.map(json).join(",") + "]"
    : typeof v === "object" ? "{" + keysOf(v).filter((k) => v[k] !== undefined).map((k) => stringify(k) + ":" + json(v[k])).join(",") + "}" : stringify(v);
  const b64 = (b) => {
    const u = ArrayBuffer.isView(b) ? new Uint8Array(b.buffer, b.byteOffset, b.byteLength) : new Uint8Array(b);
    let s = "";
    for (const x of u) s += String.fromCharCode(x);
    return toB64(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  };
  const buf = (s) => Uint8Array.from(fromB64(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0)).buffer;
  const creds = (l) => [...(l || [])].map((c) => ({ type: "public-key", id: b64(c.id) }));
  const waiting = new Map();
  const stop = (id) => send(`{"t":"phone_passkey","kind":"stop","id":${stringify(id)}}`);

  const ask = (kind, options, signal) => new Promise((yes, no) => {
    if (signal && signal.aborted) return no(signal.reason);
    const id = [...random(new Uint32Array(4))].map((n) => n.toString(36)).join("");
    waiting.set(id, { yes, no });
    if (signal) signal.addEventListener("abort", () => { if (waiting.delete(id)) { stop(id); no(signal.reason); } });
    const clicked = !!(navigator.userActivation && navigator.userActivation.isActive);
    // Valerie looks for exactly this start.
    send(`{"t":"phone_passkey","kind":"${kind}","id":${stringify(id)},"clicked":${clicked},"options":${json(options)}}`);
  });
  addEventListener("pagehide", () => { for (const id of waiting.keys()) stop(id); });

  class PublicKeyCredential {
    static async isUserVerifyingPlatformAuthenticatorAvailable() { return false; }
    static async isConditionalMediationAvailable() { return false; }
    static async getClientCapabilities() {
      return { hybridTransport: true, conditionalGet: false, conditionalCreate: false, userVerifyingPlatformAuthenticator: false, passkeyPlatformAuthenticator: true, relatedOrigins: false };
    }
    static parseCreationOptionsFromJSON(o) {
      return { ...o, challenge: buf(o.challenge), user: { ...o.user, id: buf(o.user.id) }, excludeCredentials: (o.excludeCredentials || []).map((c) => ({ ...c, id: buf(c.id) })) };
    }
    static parseRequestOptionsFromJSON(o) {
      return { ...o, challenge: buf(o.challenge), allowCredentials: (o.allowCredentials || []).map((c) => ({ ...c, id: buf(c.id) })) };
    }
  }

  const made = (c) => {
    const r = {}, text = {};
    for (const [k, v] of Object.entries(c.response)) if (typeof v === "string") { r[k] = buf(v); text[k] = v; }
    if (r.attestationObject) {
      const p = c.parts || {};
      text.transports = ["hybrid", "internal"];
      if (p.data) { text.authenticatorData = p.data; text.publicKeyAlgorithm = p.alg; if (p.key) text.publicKey = p.key; }
      Object.assign(r, {
        getTransports: () => ["hybrid", "internal"], getAuthenticatorData: () => p.data ? buf(p.data) : null,
        getPublicKeyAlgorithm: () => p.alg, getPublicKey: () => p.key ? buf(p.key) : null,
      });
    } else if (!r.userHandle) r.userHandle = null;
    const all = { id: c.id, rawId: c.rawId, type: "public-key", authenticatorAttachment: "cross-platform", clientExtensionResults: {}, response: text };
    return Object.assign(new PublicKeyCredential(), {
      id: c.id, rawId: buf(c.rawId), type: "public-key", authenticatorAttachment: "cross-platform", response: r,
      getClientExtensionResults: () => ({}), toJSON: () => all,
    });
  };
  // Valerie's answer: the phone's, or null with the error's name and words.
  Object.defineProperty(window, "__valeriePasskey", { value: (id, answer, name, words) => {
    const w = waiting.get(id);
    if (!w || !waiting.delete(id)) return;
    if (!answer) return w.no(new DOMException(words, name));
    try { w.yes(made(answer)); } catch (e) { w.no(new DOMException("The phone's answer couldn't be read.", "NotAllowedError")); }
  } });
  Object.defineProperty(window, "PublicKeyCredential", { value: PublicKeyCredential, configurable: true, writable: true });

  const real = { get: proto.get, create: proto.create };
  const replace = (k, value) => Object.defineProperty(proto, k, { configurable: true, writable: true, value });
  // Async, so what a page left out comes back as a rejection, as in every browser.
  replace("create", async function create(o) {
    const p = o && o.publicKey;
    if (!p) return real.create.call(this, o);
    const s = p.authenticatorSelection || {};
    const kinds = [...(p.pubKeyCredParams || [])].filter((k) => k.type === "public-key").map((k) => ({ type: k.type, alg: k.alg }));
    return ask("create", {
      rp: { name: String(p.rp.name || p.rp.id || location.hostname), id: p.rp.id || location.hostname },
      user: { id: b64(p.user.id), name: String(p.user.name), displayName: String(p.user.displayName || "") },
      challenge: b64(p.challenge), timeout: p.timeout, excludeCredentials: creds(p.excludeCredentials),
      pubKeyCredParams: kinds.length ? kinds : [{ type: "public-key", alg: -7 }, { type: "public-key", alg: -257 }],
      authenticatorSelection: { requireResidentKey: !!s.requireResidentKey, residentKey: s.residentKey, userVerification: s.userVerification || "preferred" },
    }, o.signal);
  });
  replace("get", async function get(o) {
    const p = o && o.publicKey;
    if (!p) return real.get.call(this, o);
    // Passkeys offered in the login box: there are none until a button is pressed.
    if (o.mediation === "conditional") return new Promise((_, no) => { if (o.signal) o.signal.aborted ? no(o.signal.reason) : o.signal.addEventListener("abort", () => no(o.signal.reason)); });
    return ask("get", { rpId: p.rpId || location.hostname, challenge: b64(p.challenge), timeout: p.timeout, allowCredentials: creds(p.allowCredentials), userVerification: p.userVerification || "preferred" }, o.signal);
  });
})();

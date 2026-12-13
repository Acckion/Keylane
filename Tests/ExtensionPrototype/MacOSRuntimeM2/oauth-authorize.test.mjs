import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { randomBytes, createHash } from "node:crypto";

// Exercise the adapter JS without mounting React or opening a browser.
const source = name => readFileSync(new URL("../../../Sources/KeylaneCore/MacOSReviewedRaycast" + name + ".swift", import.meta.url), "utf8");
const view = source("ViewAdapter");
function section(start, end, text = view) {
  const a = text.indexOf(start), b = text.indexOf(end, a);
  assert.ok(a >= 0 && b > a, start);
  return text.slice(a, b);
}
function fixture(mode = "view", capabilities = ["oauth.authorize"]) {
  const build = new Function("host", "grants", "oauthRandom", "oauthHash", "OAuthBuffer", "globalThis", `
    const stack = [{id: 1}];
    ${section("function oauthRedirect(", "export const AlertActionStyle", source("Values")).replace("export const OAuth", "const OAuth")}
    ${section("async function desktopRead(", "const AI =")}
    ${section("const requestedData =", '"""# + MacOSReviewedRaycastDataAPI.httpPrimitives')}
    ${section("function receiveData(", "function onChangeDate(")}
    const runtime = { ${section("oauthAuthorize: host.mode", "useAIPage:")} };
    ${section("if (runtime.oauthAuthorize)", "export { Cache,")}
    return { client: new PKCEClient({redirectMethod:"app", providerName:"Test"}), dataRequests, receiveData, stack };
  `);
  return build({mode}, new Set(capabilities), randomBytes, createHash, Buffer, {keylane:{decodeDataText: text => text}});
}
const url = "https://example.invalid/auth?state=a";
function reply(f, query) {
  const [request] = f.dataRequests.splice(0);
  f.receiveData({id: request.id, body: JSON.stringify("raycast://oauth?" + query)});
}

test("generated PKCE request sends a single interaction and decodes the authorization code", async () => {
  const f = fixture();
  const request = await f.client.authorizationRequest({endpoint: "https://example.invalid/auth", clientId:"test"});
  const result = f.client.authorize(request);
  assert.deepEqual(f.dataRequests, [{kind:"interaction", method:"oauthAuthorize", id:1, url:request.toURL()}]);
  reply(f, "state=" + request.state + "&code=a%2Bb");
  assert.deepEqual(await result, {authorizationCode:"a+b"});
});

test("menu has no authorize and missing grants produce no request", async () => {
  assert.equal(fixture("menu-bar").client.authorize, undefined);
  const f = fixture("view", []);
  await assert.rejects(f.client.authorize({url}), /not granted/);
  assert.deepEqual(f.dataRequests, []);
});

test("invalid outgoing state never reaches the host", async () => {
  const f = fixture();
  for (const request of [{url:url + "&%73tate=a"}, {url:url.slice(0,-1)}, {url:"https://example.invalid/"}, {url,state:"b"}])
    await assert.rejects(f.client.authorize(request), /state/);
  assert.deepEqual(f.dataRequests, []);
});

test("reject ambiguous callbacks and provider denial even with a code", async () => {
  const f = fixture();
  for (const query of ["code=x", "state=&code=x", "state=b&code=x", "state=a&%73tate=a&code=x",
                       "state=a", "state=a&code=", "state=a&code=x&code=x", "state=a&code=x&error=access_denied"]) {
    const result = f.client.authorize({url});
    reply(f, query);
    await assert.rejects(result, /OAuth/);
  }
});

test("host denial and retired page cannot complete authorization", async () => {
  const f = fixture();
  const denied = f.client.authorize({url});
  f.receiveData({id:f.dataRequests.shift().id, error:"denied"});
  await assert.rejects(denied, /denied/);
  const stale = f.client.authorize({url});
  f.stack.pop();
  reply(f, "state=a&code=x");
  await assert.rejects(stale, /retired/);
});

test("no-view PKCE authorization and stored token reuse without background login", async () => {
  let snapshot = "[]", calls = 0;
  function client(grants) {
    const build = new Function("oauthRandom", "oauthHash", "OAuthBuffer", "globalThis", [
      section("function oauthRedirect(", "export const AlertActionStyle", source("Values")).replace("export const OAuth", "const OAuth"),
      section("const nativeStorageRead =", "export const LocalStorage", source("LocalStorage")),
      section("function desktopRequest(", "function desktopOperation(", source("API")),
      'return new PKCEClient({providerName:"Test", redirectMethod:"app"});'
    ].join("\n"));
    return build(randomBytes, createHash, Buffer, { keylane: {
      desktopGrants: grants,
      localStorageSnapshot: snapshot,
      updateLocalStorage(value) { snapshot = value; return true; },
      desktop(method, url) {
        calls++;
        assert.equal(method, "oauthAuthorize");
        const params = new URL(url).searchParams;
        assert.equal(params.get("code_challenge_method"), "S256");
        return JSON.stringify("raycast://oauth?code=test%2Bcode&state=" + params.get("state"));
      }
    }});
  }
  const foreground = client(["oauth.authorize"]);
  const request = await foreground.authorizationRequest({endpoint:"https://example.invalid/login", clientId:"test"});
  const { authorizationCode } = await foreground.authorize(request);
  assert.equal(authorizationCode, "test+code");
  assert.equal(createHash("sha256").update(request.codeVerifier).digest("base64url"), request.codeChallenge);
  await foreground.setTokens({access_token:"fixture", refresh_token:"synthetic", expires_in:3600});
  const background = client([]);
  assert.equal(background.authorize, undefined);
  assert.equal((await background.getTokens()).accessToken, "fixture");
  assert.equal((await background.getTokens()).isExpired(), false);
  await background.removeTokens();
  assert.equal(await client([]).getTokens(), undefined);
  assert.equal(calls, 1);
});

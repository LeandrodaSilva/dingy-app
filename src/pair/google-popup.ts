import { initializeApp, getApps } from "firebase/app";
import { browserPopupRedirectResolver, GoogleAuthProvider, inMemoryPersistence, initializeAuth, signInWithPopup, signOut } from "firebase/auth";

/** Google's popup, through the server's Firebase project: the ID token to hand the server, which issues its own session.
 * Firebase keeps nothing in this browser (in-memory persistence), so signing out of the app is signing out. */
export async function googleIdToken(config: { apiKey: string; authDomain: string; projectId: string }): Promise<string> {
  const app = getApps().find((existing) => existing.name === "omb-sign-in") ?? initializeApp(config, "omb-sign-in");
  const auth = initializeAuthOnce(app);
  const provider = new GoogleAuthProvider();
  provider.setCustomParameters({ prompt: "select_account" });
  const credential = await signInWithPopup(auth, provider);
  const token = await credential.user.getIdToken();
  await signOut(auth);
  return token;
}

const auths = new WeakMap<object, ReturnType<typeof initializeAuth>>();
function initializeAuthOnce(app: Parameters<typeof initializeAuth>[0]) {
  let auth = auths.get(app);
  if (!auth) {
    auth = initializeAuth(app, { persistence: inMemoryPersistence, popupRedirectResolver: browserPopupRedirectResolver });
    auths.set(app, auth);
  }
  return auth;
}

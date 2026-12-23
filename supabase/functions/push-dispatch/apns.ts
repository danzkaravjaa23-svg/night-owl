// Minimal APNs HTTP/2 provider client (token-based auth, ES256).
// The private key stays server-only (Edge secret APNS_PRIVATE_KEY).

export interface ApnsConfiguration {
  teamId: string;
  keyId: string;
  privateKey: string; // PKCS#8 PEM from the .p8 file
  topic: string; // the app's bundle identifier
}

export interface ApnsResult {
  status: number;
  reason?: string;
}

export class ApnsConfigurationError extends Error {}

const encoder = new TextEncoder();
const HOSTS = {
  production: "https://api.push.apple.com",
  development: "https://api.sandbox.push.apple.com",
} as const;
export type ApnsEnvironment = keyof typeof HOSTS;
export type PushType = "alert" | "voip";

function base64url(value: Uint8Array): string {
  let binary = "";
  for (const byte of value) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function apnsConfiguration(env: (name: string) => string | undefined): ApnsConfiguration {
  const config = {
    teamId: env("APNS_TEAM_ID") ?? "",
    keyId: env("APNS_KEY_ID") ?? "",
    privateKey: env("APNS_PRIVATE_KEY") ?? "",
    topic: env("APNS_TOPIC") ?? "",
  };
  if (!/^[A-Z0-9]{10}$/.test(config.teamId) || !/^[A-Z0-9]{10}$/.test(config.keyId) ||
    !/^[A-Za-z0-9][A-Za-z0-9.-]{2,199}$/.test(config.topic) || !config.privateKey ||
    config.privateKey.length > 8192) {
    throw new ApnsConfigurationError("apns_not_configured");
  }
  return config;
}

/** Tokens must be reused (Apple throttles new ones) and renewed within an hour. */
const TOKEN_LIFETIME_SECONDS = 50 * 60;
/** One attempt is short so that a retry still fits inside the trigger's 15 s wait. */
export const ATTEMPT_TIMEOUT_MS = 4000;

export class ApnsClient {
  private current?: Promise<string>;
  private issuedAt = 0;
  private refused?: string;
  private key?: Promise<CryptoKey>;

  constructor(
    private readonly config: ApnsConfiguration,
    private readonly fetcher: typeof fetch = fetch,
    private readonly clock: () => number = Date.now,
    /** The token all copies of this function share; [offer] is a new one. */
    private readonly shared: (offer?: string, refused?: string) => Promise<string | null> = () => Promise.resolve(null),
  ) {}

  private signingKey(): Promise<CryptoKey> {
    this.key ??= (async () => {
      const pem = this.config.privateKey.replace(/\\n/g, "\n").trim();
      if (!pem.startsWith("-----BEGIN PRIVATE KEY-----") || !pem.endsWith("-----END PRIVATE KEY-----")) {
        throw new ApnsConfigurationError("apns_not_configured");
      }
      const der = Uint8Array.from(atob(pem.replace(/-----[^-]+-----/g, "").replace(/\s/g, "")), (c) => c.charCodeAt(0));
      return await crypto.subtle.importKey("pkcs8", der, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
    })();
    return this.key;
  }

  /** One token for all devices of a push: they ask for it at the same time. */
  providerToken(): Promise<string> {
    const now = Math.floor(this.clock() / 1000);
    if (!this.current || now - this.issuedAt >= TOKEN_LIFETIME_SECONDS) {
      this.issuedAt = now;
      const asked: Promise<string> = this.newToken(now).catch((error) => {
        if (this.current === asked) this.current = undefined;
        throw error;
      });
      this.current = asked;
    }
    return this.current;
  }

  private async newToken(now: number): Promise<string> {
    const ask = (offer?: string) => this.shared(offer, this.refused).catch(() => null);
    let jwt = await ask();
    if (!jwt) {
      const own = await this.signed(now);
      jwt = await ask(own) ?? own;
    }
    // A shared one was signed earlier: it is renewed by its own age.
    this.issuedAt = JSON.parse(atob(jwt.split(".")[1].replace(/-/g, "+").replace(/_/g, "/"))).iat;
    return jwt;
  }

  private async signed(now: number): Promise<string> {
    const head = base64url(encoder.encode(JSON.stringify({ alg: "ES256", kid: this.config.keyId })));
    const claims = base64url(encoder.encode(JSON.stringify({ iss: this.config.teamId, iat: now })));
    const input = `${head}.${claims}`;
    const signature = new Uint8Array(
      await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, await this.signingKey(), encoder.encode(input)),
    );
    return `${input}.${base64url(signature)}`;
  }

  /** Apple said the provider token expired: another one on the next send. */
  async resetProviderToken(): Promise<void> {
    const used = this.current;
    this.current = undefined;
    this.refused = await used?.catch(() => undefined) ?? this.refused;
  }

  /**
   * One push. "voip" is a PushKit call push: the app's ".voip" topic, and it
   * expires with the ring (a call delivered later would ring for nobody).
   */
  async send(
    deviceToken: string,
    environment: ApnsEnvironment,
    payload: unknown,
    pushType: PushType = "alert",
  ): Promise<ApnsResult> {
    if (!/^[0-9a-f]{64,200}$/.test(deviceToken)) return { status: 400, reason: "BadDeviceToken" };
    const host = HOSTS[environment];
    if (!host) return { status: 400, reason: "BadEnvironment" };
    const response = await this.fetcher(`${host}/3/device/${deviceToken}`, {
      method: "POST",
      headers: {
        authorization: `bearer ${await this.providerToken()}`,
        "apns-topic": pushType === "voip" ? `${this.config.topic}.voip` : this.config.topic,
        "apns-push-type": pushType,
        "apns-priority": "10",
        "apns-expiration": String(Math.floor(this.clock() / 1000) + (pushType === "voip" ? 45 : 24 * 3600)),
        "content-type": "application/json",
      },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(ATTEMPT_TIMEOUT_MS),
    });
    let reason: string | undefined;
    if (response.status !== 200) {
      try {
        const body = await response.json();
        if (typeof body?.reason === "string" && /^[A-Za-z]{1,64}$/.test(body.reason)) reason = body.reason;
      } catch {
        // Apple's error body is optional; the status alone decides.
      }
    } else {
      await response.body?.cancel();
    }
    return { status: response.status, reason };
  }
}

/** Apple says this token will never work again: forget it. */
export function tokenIsGone(result: ApnsResult): boolean {
  return result.status === 410 ||
    (result.status === 400 && ["BadDeviceToken", "DeviceTokenNotForTopic"].includes(result.reason ?? ""));
}

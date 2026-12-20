# Put the Model Online with a UI, Behind Google Login (IAP)

This guide explains how to take the Ollama/Gemma model you already run in GKE
and make it a real website: a chat **UI** on the internet, protected by
**Google login (IAP)**, so only people you allow can use it.

The language here is kept simple on purpose.

---

## The Big Picture

Right now the model only works on your laptop through `kubectl port-forward`.
We want this instead:

```
Internet
   │
   ▼
HTTPS Load Balancer   (the public door, with a lock = HTTPS)
   │
   ▼
IAP                   (the guard: "show your Google account first")
   │
   ▼
Open WebUI            (the chat website people see)
   │
   ▼
Ollama / Gemma        (stays private inside the cluster)
```

Key idea: **only the UI is public. The model stays hidden inside the cluster.**
People talk to the UI; the UI talks to the model privately.

---

## Words You Will See (short meanings)

- **Ingress** — a rule that says "traffic from the internet goes to this app".
  It creates the public **Load Balancer** for you.
- **Load Balancer** — the single public address people connect to.
- **HTTPS / SSL certificate** — the lock in the browser. It makes the connection
  secure. IAP will not work without it.
- **Managed Certificate** — Google creates and renews that lock for you, for free.
  It needs a real domain (like `gemma.example.com`).
- **IAP (Identity-Aware Proxy)** — a guard in front of your app. Before anyone
  reaches the UI, IAP asks them to log in with Google and checks if they are allowed.
- **OAuth client** — an ID and secret that lets IAP use Google login.
- **Open WebUI** — a ready-made chat website for Ollama. Ollama has no UI by itself,
  so we add this in front of it.
- **PVC (Persistent Volume Claim)** — a disk that survives restarts. We use it so the
  model is not downloaded again every time the pod restarts.

---

## Before You Start

You need:

- A domain you control, for example `gemma.example.com`.
- Your project: `PROJECT_ID=dbt-pet03`, region `europe-west4`.
- The cluster already running (from `gke_setup.sh`).

In the steps below, replace `gemma.example.com` with your real domain.

> ℹ️ **Ollama version:** `gemma-deployment.yaml` uses a recent Ollama image
> (`ollama/ollama:latest`). An older tag like `0.12.10` fails to pull `gemma3` with a
> `412 ... requires a newer version of Ollama` error. Keep a recent version, and once
> it works, pin the exact version (see what `latest` resolved to) so a future image
> change cannot break the pull again.

---

## Step 1 — Reserve a Fixed Public Address

```bash
gcloud compute addresses create gemma-ip --global
gcloud compute addresses describe gemma-ip --global --format="value(address)"
```

**What this means:** You get one public IP address that never changes. The website
will always live at this address.

Now go to your domain settings and add an **A record** that points
`gemma.example.com` to that IP address.

**What this means:** You connect your human-friendly name to the number (the IP).

---

## Step 2 — Turn On Google Login (IAP) and Make an OAuth Client

1. In the Google Cloud Console, open **APIs & Services → OAuth consent screen**
   and fill it in (app name, your email). This is the login screen users will see.
2. Open **Security → Identity-Aware Proxy** and enable it.
3. Create an **OAuth client** (type: Web). You get a **client ID** and a **client secret**.

Then save them in the cluster as a secret:

```bash
kubectl create secret generic iap-oauth \
  --from-literal=client_id=YOUR_CLIENT_ID \
  --from-literal=client_secret=YOUR_CLIENT_SECRET
```

**What this means:** IAP needs permission to use Google login. The client ID and
secret are that permission. We store them safely inside the cluster.

> ⚠️ **Important for the manual client:** in the OAuth client settings you MUST add
> this **authorized redirect URI**, or login fails with `redirect_uri_mismatch`:
> ```
> https://iap.googleapis.com/v1/oauth/clientIds/YOUR_CLIENT_ID:handleRedirect
> ```

> 💡 **Easier option:** newer GKE can use a **Google-managed OAuth client**. Then you
> skip this whole step and the secret — just set `iap.enabled: true` in Step 5 with no
> `oauthclientCredentials`. Check the current GKE "IAP for Ingress" page to confirm it
> is available in your project, and use it if so.

---

## Step 3 — Keep the Model on a Disk (PVC)

First create the disk itself (this is the missing piece — the volume must exist):

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: ollama-models
spec:
  accessModes: ["ReadWriteOnce"]
  resources:
    requests:
      storage: 20Gi
```

Then attach it to the Ollama deployment so the model is downloaded **once**:

```yaml
# in the Ollama Deployment spec.template.spec:
volumeMounts:
  - name: ollama-data
    mountPath: /root/.ollama
volumes:
  - name: ollama-data
    persistentVolumeClaim:
      claimName: ollama-models
```

> ⚠️ Also set the deploy's update strategy to **Recreate**:
> ```yaml
> spec:
>   strategy:
>     type: Recreate
> ```
> **Why:** this disk type (ReadWriteOnce) can attach to only one pod at a time. The
> default "RollingUpdate" tries to start a new pod before the old one lets go, so it
> gets **stuck forever**. `Recreate` stops the old pod first, then starts the new one.

**What this means:** Without this, every restart re-downloads Gemma (slow, and the
cause of your earlier problems). With a disk, the model stays.

---

## Step 4 — Add the Chat Website (Open WebUI)

Create a Deployment and Service for Open WebUI. The important part is telling it
where the model lives:

```yaml
env:
  - name: OLLAMA_BASE_URL
    value: "http://llm-service:8000"   # your existing Ollama service
resources:
  requests:
    cpu: "500m"
    memory: "1Gi"
volumeMounts:
  - name: webui-data
    mountPath: /app/backend/data   # accounts + chat history live here
volumes:
  - name: webui-data
    persistentVolumeClaim:
      claimName: open-webui-data   # create this PVC too, like in Step 3
```

Open WebUI listens on port **8080**.

> ⚠️ Give Open WebUI its **own** disk (`open-webui-data`). Without it, every restart
> wipes all user accounts and chat history. It also needs `resources.requests` — if you
> leave them out, Autopilot picks defaults for you (and the cost is harder to predict).

**What this means:** This is the website people will actually open and chat in.
It sends their questions to your private Ollama service.

---

## Step 5 — Turn On the Guard for the Website (BackendConfig)

```yaml
apiVersion: cloud.google.com/v1
kind: BackendConfig
metadata:
  name: iap-config
spec:
  timeoutSec: 600          # LLM answers are slow; the default 30s causes 502/504 errors
  iap:
    enabled: true
    oauthclientCredentials:
      secretName: iap-oauth
```

> ⚠️ Keep `timeoutSec: 600`. The load balancer's default wait is only **30 seconds**.
> A model reply can take longer than that, and without this line the connection is cut
> in the middle of the answer (you see a 502 or 504 error).

Then add this label to the Open WebUI **Service**:

```yaml
annotations:
  cloud.google.com/backend-config: '{"default":"iap-config"}'
```

**What this means:** This connects IAP (the guard) to your website. Now the guard
stands in front of Open WebUI.

---

## Step 6 — Ask Google for the Lock (Managed Certificate)

```yaml
apiVersion: networking.gke.io/v1
kind: ManagedCertificate
metadata:
  name: gemma-cert
spec:
  domains:
    - gemma.example.com
```

**What this means:** Google will create the HTTPS lock for your domain, for free,
and keep it renewed. This can take up to ~60 minutes to become active.

---

## Step 7 — Open the Public Door (Ingress)

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
metadata:
  name: gemma-ingress
  annotations:
    kubernetes.io/ingress.global-static-ip-name: "gemma-ip"
    networking.gke.io/managed-certificates: "gemma-cert"
    kubernetes.io/ingress.class: "gce"
spec:
  rules:
    - host: gemma.example.com
      http:
        paths:
          - path: /
            pathType: Prefix
            backend:
              service:
                name: open-webui
                port:
                  number: 8080
```

**What this means:** This builds the Load Balancer, attaches your fixed IP and your
HTTPS lock, and sends all visitors to the Open WebUI website.

---

## Step 8 — Decide Who Is Allowed In

IAP blocks everyone by default. Give access to the people you trust:

```bash
gcloud iap web add-iam-policy-binding \
  --resource-type=backend-services \
  --service=BACKEND_SERVICE_NAME \
  --member='user:sajad.ahmadi.arc@gmail.com' \
  --role='roles/iap.httpsResourceAccessor'
```

(You find `BACKEND_SERVICE_NAME` with `gcloud compute backend-services list`.)

> ⚠️ **Order matters:** the backend service does not exist until the Ingress (Step 7)
> has finished building the load balancer. So run this step **after** Step 7, once
> `gcloud compute backend-services list` actually shows a name (like `k8s1-...`).

**What this means:** Only the Google accounts you list here can open the website.
Everyone else gets stopped at the login.

---

## Step 9 — Wait, Then Visit

```bash
# check the certificate is ready (want: Active)
kubectl get managedcertificate gemma-cert

# check the load balancer got the IP
kubectl get ingress gemma-ingress
```

When the certificate is **Active**, open:

```
https://gemma.example.com
```

You should see a Google login first, then your chat UI.

**What this means:** The whole chain now works: domain → lock → guard → website → model.

---

## How Long Will It Take?

- Load balancer: ~5–15 minutes to be ready.
- Certificate: usually 15–60 minutes to become **Active**. Be patient here.

---

## Want a Bigger Model Later?

`gemma3:1b` runs on CPU. For bigger models (`gemma3:4b`, `12b`, `27b`) you will need
a **GPU**: add a GPU request and an Autopilot GPU `nodeSelector` to the Ollama pod.
Bigger model = better answers, but higher cost.

---

## What Will It Cost? (per month, rough)

GKE Autopilot charges for the **CPU and memory your pods ask for**, not for servers.
Prices are approximate (europe-west4, running all day) and can change — always check
the current rates.

> ⚠️ Your current manifest asks for **8 vCPU + 8Gi**. That is very big for a 1b model
> and is the main cost. Lower it to **2 vCPU + 4Gi** and you save a lot.

| Thing | Big (8 vCPU) | Right-sized (2 vCPU) |
|---|---|---|
| Cluster fee | ~$0 (first Autopilot cluster is free) | ~$0 |
| Ollama pod (CPU) | ~$260 | ~$65 |
| Ollama pod (memory) | ~$29 | ~$14 |
| Open WebUI pod | ~$20 | ~$20 |
| Load balancer | ~$18 | ~$18 |
| Static IP | ~$4 | ~$4 |
| Disk (PVC) | ~$1 | ~$1 |
| **Total (24/7)** | **~$330** | **~$120** |

**What this means:** the model pod is most of the bill. Make it smaller first.

A **GPU** (for the bigger models) is a big jump: about **$500–700/month** if it runs
all day. Only use it when you really need it.

> ℹ️ **Not in the table:** the load balancer also charges a small amount **per GB of
> traffic** it handles, plus **internet egress** (data leaving Google). These depend on
> how much you use it, so they are extra on top of the numbers above — small for a
> personal project, but not zero.

---

## Save Money When You Are Not Using It

You do not pay for a pod that is turned off. But the **load balancer** and the
**IP** keep costing money until you remove them. Here are three levels:

### Level 1 — Turn off the model (fastest to bring back)

```bash
kubectl scale deploy/ollama-gemma --replicas=0   # stop the model
kubectl scale deploy/open-webui   --replicas=0   # stop the UI too
# later, to bring it back:
kubectl scale deploy/ollama-gemma --replicas=1
kubectl scale deploy/open-webui   --replicas=1
```

**Cost while off: ~$23/month** (load balancer + IP + disk).
**What this means:** the model is free while stopped, but the public door is still open
and still costs money. Good if you come back in a few days.

### Level 2 — Also remove the public door

```bash
kubectl delete ingress gemma-ingress   # removes the load balancer (~$18 saved)
```

**Cost while off: ~$5/month** (IP + disk).
**What this means:** cheaper, but next time you re-apply the Ingress the HTTPS lock
must validate again (15–60 min) before the site works. Your IP and domain stay the same.

### Level 3 — Shut everything down (cheapest)

```bash
kubectl delete ingress gemma-ingress            # remove load balancer
gcloud compute addresses delete gemma-ip --global   # free the IP (must remove LB first)
bash gke_teardown.sh                            # delete the cluster
```

**Cost while off: ~$0 on GCP** (only your yearly domain fee stays).
**What this means:** almost nothing to pay. But the freed IP is **not yours anymore** —
when you come back you get a **new IP**, so you must update your domain's A record and
wait for DNS to update. Rebuild everything from the scripts and this guide.

---

## Quick Rule

- Back in a few days → **Level 1** (scale to zero).
- Parking it for a while → **Level 2** (also delete the Ingress), keep the IP.
- Done for a long time → **Level 3** (delete all, release the IP).

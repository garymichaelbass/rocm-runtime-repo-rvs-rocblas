# AMD Developer Cloud — Initial Registration

_Last updated: YYYY-MM-DD_

This guide walks you through registering for the AMD Developer Cloud, generating an SSH key, and spinning up your first GPU droplet so you can run the ROCm install script in this repository.

> **Conventions used below**
> - `<username>` — your Windows account name
> - `<hostname>` — your local machine's hostname
> - `<DROPLET_IP>` — the public IPv4 address shown in your droplet panel after it boots
> Replace these placeholders with your own values.

---

## 1. Create an account

1. Go to <https://amd.digitalocean.com/>.
2. To the right of "Don't have an account?", click **Sign up**.
3. Check the box for "I agree to the Terms..." then click **Sign Up with Email**.
4. Enter your full name, email address, and password, then click **Sign Up**.
5. Open the verification email from DigitalOcean and click the link to finish creating your AMD Developer Cloud account.
6. Once logged in, you can request a GPU limit increase if needed. A reasonable "Reason for increase" is something like:
   > _"I am working on low-level programming and would like to evaluate AMD GPUs."_

---

## 2. Generate an SSH key

You'll need an SSH key pair to log into your droplet.

> **Important:** an SSH key pair has two files. The `.pub` file is your **public** key — that's the one you upload to AMD/DigitalOcean. The file *without* `.pub` is your **private** key — keep it on your local machine and never paste it into any web form, repo, or chat. **Use a passphrase** so that even if the private key file is stolen it isn't immediately usable.

Open a Windows terminal (PowerShell) and run `ssh-keygen`:

```text
PS> ssh-keygen -t ed25519
Generating public/private ed25519 key pair.
Enter file in which to save the key (C:\Users\<username>\.ssh\id_ed25519): C:\Users\<username>\.ssh\amd-devcloud-key
Enter passphrase (empty for no passphrase): ********
Enter same passphrase again:                ********
Your identification has been saved in C:\Users\<username>\.ssh\amd-devcloud-key
Your public key has been saved in C:\Users\<username>\.ssh\amd-devcloud-key.pub
The key fingerprint is:
SHA256:XXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX <username>@<hostname>
The key's randomart image is:
[randomart omitted]
```

This produces two files in `C:\Users\<username>\.ssh\`:

| File | What it is | Where it goes |
|------|------------|---------------|
| `amd-devcloud-key`     | **Private** key | Stays on your local machine. Never share. |
| `amd-devcloud-key.pub` | **Public** key  | Uploaded to AMD Developer Cloud (next step). |

### Passphrases and automation

A passphrase-protected key is the right choice for interactive use, but it adds friction when you run a script that invokes SSH on your behalf — the passphrase is requested for every connection the script makes. There are two ways to handle this.

**Interactive sessions (recommended).** Load the key into the OpenSSH agent once at the start of your terminal session. The agent caches the unlocked key in memory, and any subsequent `ssh` calls — including those made by scripts you launch from that session — use it transparently with no further prompts.

```text
PS> ssh-add C:\Users\<username>\.ssh\amd-devcloud-key
```

**Fully unattended automation.** If you need true zero-input automation (for example, a scheduled task with no human at the keyboard), create a separate key file without a passphrase and use it only for that purpose. The simplest approach is to copy your existing private key and strip the passphrase from the copy:

```text
PS> Copy-Item C:\Users\<username>\.ssh\amd-devcloud-key C:\Users\<username>\.ssh\amd-devcloud-key-nopassphrase
PS> ssh-keygen -p -f C:\Users\<username>\.ssh\amd-devcloud-key-nopassphrase
```

Enter your existing passphrase when prompted for the old one, then press Enter twice to leave the new passphrase blank. Reference this no-passphrase copy with `ssh -i ...\amd-devcloud-key-nopassphrase ...` in your automation. The keypair is mathematically identical to the original, so the public key already uploaded to AMD authenticates both — no need to re-upload anything.

> **Security tradeoff:** anyone with read access to `amd-devcloud-key-nopassphrase` has immediate access to your droplet — there's no passphrase standing in their way. Keep it out of cloud-synced folders (OneDrive, Dropbox, iCloud), out of any Git repo, and off shared backups. For stronger isolation, generate a *fresh* keypair dedicated to automation rather than copying your primary key — `ssh-keygen -t ed25519 -f amd-devcloud-key-auto -N ""` — and upload its public key to AMD as a second authorized key. That way you can revoke the automation key on its own if it ever leaks, without having to rotate your interactive key.

---

## 3. Create your first GPU droplet

1. Go to <https://amd.digitalocean.com/> and log in.
2. From your "My AMD Home" page, click **Create a GPU Droplet**.
3. Click **Add SSH Key**.
4. Open your **public** key file in Notepad:
   ```
   C:\Users\<username>\.ssh\amd-devcloud-key.pub
   ```
   (Note the `.pub` extension — make sure you are not opening the private key by mistake.)
5. Copy the entire contents and paste them into the **SSH Key content** box.
6. Give the key a descriptive name, for example `MyAmdPublicKey-YYYYMMDD`.

On the **Create GPU Droplet** page, choose:

- **GPU Plan:** `MI300X`
- **Image:** `ROCm™ Software`
- **SSH Key:** the key you just added

Click **Create GPU Droplet** to launch.

> **Billing note:** GPU droplets bill by the hour while running. Check the current price displayed on the page before you confirm, and **destroy the droplet when you're done** to avoid surprise charges.

Wait a few minutes for the system to boot, then copy the **Public IPv4** address from the droplet panel — you'll need it for the next step.

---

## 4. Log in to the droplet

Open a Windows command line and SSH in, referencing your private key. Enter your passphrase when prompted.

```text
C:\Users\<username>> ssh -i C:\Users\<username>\.ssh\amd-devcloud-key root@<DROPLET_IP>
Enter passphrase for key 'C:\Users\<username>\.ssh\amd-devcloud-key':
Welcome to Ubuntu 24.04.3 LTS (GNU/Linux 6.8.0-87-generic x86_64)

 * Documentation:  https://help.ubuntu.com
 * Management:     https://landscape.canonical.com
 * Support:        https://ubuntu.com/pro

********************************************************************************

Welcome to DigitalOcean's ROCm Droplet 1-Click.
To keep this Droplet secure, the UFW firewall is enabled.
All ports are BLOCKED except 22 (SSH), 80 (HTTP), and 443 (HTTPS).

Access the Jupyter Server:
  * http://<DROPLET_IP>
  * Token: <shown in your own MOTD — treat this like a password>

Both Jupyter and ROCm software are running under a Docker container.

To see Jupyter + ROCm container logs:
 * docker logs rocm

To open an interactive shell inside the Jupyter + ROCm container
(Ctrl+D to detach when you're done):
 * docker exec -it rocm /bin/bash

********************************************************************************

root@<droplet-hostname>:~#
```

You're logged in. From here you can run the ROCm install script from this repository.

---

## 5. Tearing down

When you're finished, return to the AMD Developer Cloud control panel and **destroy** the droplet (not just power it off — powered-off droplets may still incur charges depending on the plan). Verify in the droplets list that it's gone.

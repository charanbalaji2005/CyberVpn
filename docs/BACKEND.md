# Google sign-in backend

Lets an approved Google account add its phone to your server from inside the
app. The phone creates its own key and sends only the public half. VPN traffic
never passes through the backend.

You need a working WireGuard server first ([AZURE_CLOUD.md](AZURE_CLOUD.md)).
Existing peers, such as one you added by hand, keep working.

## 1. Give the VM a name
HTTPS needs a name, not just an IP. In the Azure portal, open the VM's
**Public IP address → Configuration → DNS name label**, enter a label and save.
The name is then `<label>.<region>.cloudapp.azure.com`.

## 2. Open TCP 80 and 443
**Virtual machine → Networking → Network settings → Create port rule → Inbound**:
destination ports `80,443`, protocol **TCP**, action **Allow**.

## 3. Install
From the project folder on your computer:
```bash
scp -i <key.pem> -r server/backend server/setup_backend.sh server/generate_server_config.sh azureuser@<IP>:~
ssh -i <key.pem> azureuser@<IP>
```
On the VM:
```bash
sudo DOMAIN=<name from step 1> ADMIN_EMAIL=<your Google email> bash setup_backend.sh
```
Then check `https://<name>/api/health`. It should show `{"status":"ok"}`.

## 4. Connect the phone
**Select location → Add server → Connect with Google**, enter the name from
step 1, then tap the orb.

## 5. Harden the server
Copy `server/harden_server.sh` to the VM and run `sudo bash harden_server.sh`.
It stops VPN clients from reaching each other, Azure's internal addresses and
the VM's private network, and turns on automatic security updates. Keep your
SSH session open, then check that the phone still has internet.

## Manage access
Signing in to the app works with any Google account. Using *this server* needs
an approved one:
```bash
sudo cybervpn-user add friend@gmail.com      # allow an account
sudo cybervpn-user list                      # accounts and their phones
sudo cybervpn-user revoke <public key>       # remove one phone
sudo cybervpn-user delete friend@gmail.com   # block an account and its phones
```
Each account can have 5 phones. Removing the server in the app frees its place.

## API
| Method | Path | Purpose |
|---|---|---|
| GET | `/api/health` | Is WireGuard up? |
| POST | `/api/auth/google` | Exchange a Google ID token for an API token |
| GET | `/api/servers` | Server details |
| POST | `/api/vpn/connect` | Register this phone's public key |
| POST | `/api/vpn/disconnect` | Revoke this phone's public key |
| GET | `/api/vpn/status` | Your phones and whether they are online |
| GET | `/api/vpn/stats` | Traffic per phone |

Logs: `journalctl -u cybervpn-api`. Tests: `cd server/backend`, install
`requirements.txt` plus `pytest httpx`, then run `python -m pytest`.

## Google Cloud setup
Both clients must be in the same Google Cloud project:
- **Web application**: its ID is in `lib/src/auth.dart` and in the backend.
- **Android**: package `com.cybervpn.cybervpn` and the SHA-1 of the key that
  signs the APK. An APK signed with any other key can't sign in. That includes
  GitHub Actions builds until you set up a release key (see the README).

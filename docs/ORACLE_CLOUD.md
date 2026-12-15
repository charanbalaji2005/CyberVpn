# Your own WireGuard server on Oracle Cloud (Always Free)

One Always Free VM gives you one private exit IP in your Oracle **home
region** (for example Mumbai, Hyderabad, Frankfurt or Ashburn). Oracle's free
limits and policies change, so check their current Always Free terms.

## 1. Create the VM
cloud.oracle.com → **Compute → Instances → Create instance**

| Setting | Choose |
|---|---|
| Image | **Canonical Ubuntu 24.04** (22.04 also works) |
| Shape | **VM.Standard.A1.Flex** (Ampere ARM; 1 OCPU / 6 GB is plenty) or **VM.Standard.E2.1.Micro** (AMD) |
| Networking | default VCN + public subnet, **Assign a public IPv4 address** = on |
| SSH keys | *Generate a key pair* → **download the private key** |

If you get "Out of capacity" for A1, try another availability domain, try again
later, or use E2.1.Micro.

Note the **public IP** shown on the instance page.

## 2. Open the cloud firewall (the step people miss)
Oracle filters traffic **before it reaches the VM**. Go to:

**Networking → Virtual cloud networks → *your VCN* → Security Lists →
Default Security List → Add Ingress Rules**

- Source type: CIDR · Source CIDR: `0.0.0.0/0`
- IP Protocol: **UDP**
- Destination Port Range: **51820**

(If you use a Network Security Group instead, add the same rule there.)

## 3. Install WireGuard on the VM
From the project folder on your computer:
```bash
chmod 600 ~/Downloads/ssh-key.key
scp -i ~/Downloads/ssh-key.key server/server_setup_oracle.sh server/generate_server_config.sh ubuntu@<IP>:~
ssh -i ~/Downloads/ssh-key.key ubuntu@<IP> 'sudo bash server_setup_oracle.sh'
```

What the script does, and why Oracle needs its own script:

| Oracle quirk | What breaks with a normal WireGuard install | Fix applied |
|---|---|---|
| Ubuntu images end `INPUT` and `FORWARD` with `REJECT` rules | Rules added with `-A` land **after** the REJECT and never match, so there's no handshake and no internet | Rules are **inserted** (`-I`) at the top. The UDP accept rule is saved with `netfilter-persistent` so it survives reboots |
| The network card MTU is 9000 | wg-quick picks a tunnel MTU of 8920, so large packets disappear on the 1500-byte internet: sites half-load and big downloads stall | `MTU = 1420` on server and client, plus TCP MSS clamping |
| Re-running a setup script | A normal install can wipe existing peers | Keeps existing `[Peer]` blocks and backs up the old config |
| Public IP is NAT'd | The VM doesn't know its own public IP | Detected via public IP services and saved for the client generator |

It also enables IPv4 forwarding and NAT, and starts `wg-quick@wg0` at boot.
Oracle Linux images are supported on a best-effort basis (using firewalld);
Ubuntu is recommended.

## 4. Create a profile for your phone
```bash
ssh -i ~/Downloads/ssh-key.key ubuntu@<IP> \
  'sudo bash generate_server_config.sh phone && sudo cat clients/phone.conf && sudo rm clients/phone.conf' > phone.conf
```
This gives each device its own address (the next free one in `10.8.0.0/24`),
its own keys and a preshared key. Make one profile per device (`phone`,
`tablet`, `laptop`…). The script refuses duplicate names and addresses
already in use, and tells you if the subnet is full. Profiles route
`0.0.0.0/0, ::/0` by default, so IPv6 can't leak around the tunnel.
Add `QR=1` to show a QR code in the SSH terminal, or `PRINT=1` to print the
config. Both expose the private key on screen.

Move `phone.conf` to your phone (email to yourself, cloud drive, USB). Then in
CyberVPN: **Servers → Add → Import .conf → Add server**, tap the orb, then tap
**Verify**. The exit IP should be your VM's IP.

The file contains a private key. Delete stray copies once it's imported.

## Health check & maintenance
```bash
sudo bash server_setup_oracle.sh --check      # read-only diagnosis
sudo wg show                                  # peers, handshakes, traffic
sudo bash server_setup_oracle.sh --uninstall  # remove (keys are kept)
```
**Remove a device:** `sudo wg set wg0 peer <PUBLIC_KEY> remove`, then delete
its `[Peer]` block from `/etc/wireguard/wg0.conf`.

## Troubleshooting
| Symptom in the app | Likely cause |
|---|---|
| "Connecting…" with no handshake | UDP 51820 missing from the Security List (step 2); server not running (run `--check`); wrong IP in the profile |
| Connected, but nothing loads | Server forwarding/NAT. Run `--check`, and re-run the installer if any line is ✘ |
| Some sites load, big pages stall | MTU. Make sure the profile has `MTU = 1420` (newer profiles do) |
| Worked, then stopped after weeks | The VM was stopped or reclaimed, or its public IP changed. Check the Oracle console |
| "Android couldn't start the VPN" | Another VPN app is set to always-on. Turn that off in Settings → Network → VPN |

## Staying free
- Stay within the Always Free shapes and limits listed in Oracle's current
  documentation.
- Oracle may reclaim Always Free compute instances it considers idle. Read the
  idle-instance policy for your account type if you plan to rely on this
  long term.

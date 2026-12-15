# Your own WireGuard server on Microsoft Azure

One Azure Linux VM gives you a private exit IP in any Azure region you choose
(for example Central India, East US, West Europe, or Southeast Asia).

> [!NOTE]
> Azure accounts vary: Azure Free Account offers 750 hours/month of `B1s` (or
> eligible B-series burst VMs) for the first 12 months, and Azure for Students
> provides credits without a credit card. After free allowances expire,
> standard VM and outbound bandwidth charges apply — set an Azure budget alert.

## 1. Create the VM
portal.azure.com → **Virtual machines → Create → Azure virtual machine**

| Setting | Choose |
|---|---|
| Image | **Ubuntu Server 24.04 LTS** (22.04 LTS also works) |
| Size | **Standard_B1s** (1 vCPU / 1 GB) or **Standard_B2pts_v2** / **Standard_B2ats_v2** |
| Authentication | **SSH public key** → *Generate new key pair* → download the `.pem` key |
| Username | `azureuser` (default) |
| Inbound ports | Allow selected ports: **SSH (22)** |
| Public IP | **Standard** SKU, **Static** assignment (keeps your IP across stop/deallocate) |

Note the **Public IP address** shown on the VM's Overview page.

## 2. Open UDP 51820 in Azure's firewall (NSG)
Azure filters traffic in the **Network Security Group (NSG)** before it reaches
the VM. Go to:

**Virtual machine → Networking → Network settings → Create port rule → Inbound port rule**

- Source: **Any** · Source port ranges: `*`
- Destination: **Any** · Service: **Custom** · Destination port ranges: **51820**
- Protocol: **UDP**
- Action: **Allow** · Priority: `310` · Name: `Allow-WireGuard-51820`

### Or create the VM + NSG rule via Azure CLI (`az`)
```bash
az group create --name cybervpn-rg --location centralindia
az vm create \
  --resource-group cybervpn-rg \
  --name cybervpn-vm \
  --image Ubuntu2404 \
  --size Standard_B1s \
  --admin-username azureuser \
  --generate-ssh-keys \
  --public-ip-sku Standard
az vm open-port \
  --resource-group cybervpn-rg \
  --name cybervpn-vm \
  --port 51820 \
  --protocol UDP \
  --priority 310
```

## 3. Install WireGuard on the VM
From the project folder on your computer:
```bash
chmod 600 ~/Downloads/cybervpn-azure_key.pem
scp -i ~/Downloads/cybervpn-azure_key.pem server/server_setup_azure.sh server/generate_server_config.sh azureuser@<IP>:~
ssh -i ~/Downloads/cybervpn-azure_key.pem azureuser@<IP> 'sudo bash server_setup_azure.sh'
```

What `server_setup_azure.sh` handles:
- Detects your default WAN interface (`eth0` or Accelerated Networking `enP*`) and enables IPv4 forwarding.
- Inserts `INPUT`, `FORWARD`, and `NAT MASQUERADE` rules cleanly and updates `ufw` if active.
- Pins `MTU = 1420` and clamps TCP MSS (`--clamp-mss-to-pmtu`) to avoid packet black-holing over SDN encapsulation and mobile networks.
- Saves `/etc/wireguard/cybervpn.env` so `generate_server_config.sh` works identically on both Azure and Oracle Cloud, while preserving existing keys and `[Peer]` blocks on re-runs.

## 4. Create a profile for your phone
```bash
ssh -i ~/Downloads/cybervpn-azure_key.pem azureuser@<IP> \
  'sudo bash generate_server_config.sh phone && sudo cat clients/phone.conf && sudo rm clients/phone.conf' > phone.conf
```
This allocates the next free IP in `10.8.0.0/24`, generates a unique client
keypair and `PresharedKey`, enables full-tunnel IPv4 + IPv6 leak blocking
(`0.0.0.0/0, ::/0`), and deletes the server-side `.conf` once printed.

Move `phone.conf` to your phone (or copy its text), then in CyberVPN:
**Locations → Add server → Import .conf** (or **Paste**) → **Add server** → tap the orb → **Settings → Verify**.

> [!TIP]
> You can also generate a keypair inside the app (**Locations → New tunnel**)
> and copy the derived **Public key** if you prefer registering a peer manually
> on the VM (`sudo wg set wg0 peer <PUBLIC_KEY> allowed-ips 10.8.0.x/32`).

## Health check & maintenance
```bash
sudo bash server_setup_azure.sh --check       # read-only diagnosis
sudo wg show                                  # peers, handshakes, traffic
sudo bash server_setup_azure.sh --uninstall   # remove (keys are kept)
```
**Remove a device:** `sudo wg set wg0 peer <PUBLIC_KEY> remove`, then delete
its `[Peer]` block from `/etc/wireguard/wg0.conf`.

## Troubleshooting
| Symptom in the app | Likely cause |
|---|---|
| `Connecting…` with no handshake | Inbound **UDP 51820** missing from Azure NSG (step 2), or `wg-quick@wg0` not running (run `--check`) |
| Connected, but pages fail to load | Forwarding / NAT / UFW route rule missing — run `--check` and re-run `server_setup_azure.sh` |
| Works, then IP changes after stopping VM | Public IP was not **Standard / Static** — update `Endpoint` or attach a Static Standard Public IP |
| Ping bars show `no ping` while VPN works | SSH port **22** is restricted in NSG (CyberVPN measures ping via TCP 22; the tunnel still works) |

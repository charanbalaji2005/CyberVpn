import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'background.dart';
import 'glass.dart';

void openOracleGuide(BuildContext context) {
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const OracleGuideScreen()));
}

/// Step-by-step: a free Oracle Cloud VM as your own WireGuard exit server.
class OracleGuideScreen extends StatefulWidget {
  const OracleGuideScreen({super.key});

  @override
  State<OracleGuideScreen> createState() => _OracleGuideScreenState();
}

class _Step {
  const _Step(this.title, this.body, [this.cmd]);
  final String title;
  final String body;
  final String? cmd;
}

class _OracleGuideScreenState extends State<OracleGuideScreen> {
  final _ip = TextEditingController();
  final _key = TextEditingController();

  @override
  void dispose() {
    _ip.dispose();
    _key.dispose();
    super.dispose();
  }

  List<_Step> get _steps {
    final ip = _ip.text.trim().isEmpty ? '<VM_PUBLIC_IP>' : _ip.text.trim();
    final key = _key.text.trim().isEmpty ? '~/Downloads/ssh-key.key' : _key.text.trim();
    final ssh = 'ssh -i $key ubuntu@$ip';
    return [
      const _Step(
        'Create the free VM',
        'cloud.oracle.com → Compute → Instances → Create instance.\n'
            '• Image: Canonical Ubuntu 24.04 (or 22.04)\n'
            '• Shape: VM.Standard.A1.Flex (Ampere) or VM.Standard.E2.1.Micro — both “Always Free”\n'
            '• Keep “Assign a public IPv4 address” on and download the SSH private key.\n'
            'Your home region decides the exit country.',
      ),
      const _Step(
        'Open UDP 51820 in Oracle’s cloud firewall',
        'Networking → Virtual cloud networks → your VCN → Security Lists → Default Security List → Add Ingress Rules:\n'
            'Source CIDR 0.0.0.0/0 · IP Protocol UDP · Destination port 51820.\n'
            'The VM cannot do this for you — skipping it is the #1 reason for “Connecting…” forever.',
      ),
      _Step(
        'Copy the two server scripts to the VM',
        'From a computer, in the folder with this project’s server/ directory:',
        'chmod 600 $key\nscp -i $key server/server_setup_oracle.sh server/generate_server_config.sh ubuntu@$ip:~',
      ),
      _Step(
        'Install WireGuard on the VM',
        'Fixes Oracle’s iptables REJECT rules and 9000-byte MTU, sets up NAT, makes it survive reboots. Safe to re-run.',
        "$ssh 'sudo bash server_setup_oracle.sh'",
      ),
      _Step(
        'Make a profile for this phone',
        'Creates a unique client (its own IP and keys) and saves it to phone.conf on your computer, then deletes the server-side copy.',
        "$ssh 'sudo bash generate_server_config.sh phone && sudo cat clients/phone.conf && sudo rm clients/phone.conf' > phone.conf",
      ),
      const _Step(
        'Add it in CyberVPN',
        'Get the text onto this phone (email it to yourself, a notes app, or run step 5 in an SSH app such as Termius). '
            'Then: Servers → Add → Paste or Import .conf → Add server → tap the orb.\n'
            'Finally tap Verify under Exit IP — it should show the VM’s public IP.',
      ),
      _Step(
        'Stuck on “Connecting…”?',
        'Re-check step 2, then run the built-in health check on the VM:',
        "$ssh 'sudo bash server_setup_oracle.sh --check'",
      ),
      const _Step(
        'Keep it free',
        'Stay inside Oracle’s Always Free limits (check their current terms). Oracle may reclaim Always Free VMs it considers idle; '
            'if that worries you, read Oracle’s idle-instance policy for your account type.',
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final steps = _steps;
    return Scaffold(
      backgroundColor: Palette.night,
      body: Stack(
        children: [
          const Positioned.fill(child: LiquidBackground()),
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
                  children: [
                    Row(
                      children: [
                        GlassIconButton(
                          icon: Icons.arrow_back_rounded,
                          tooltip: 'Back',
                          onTap: () => Navigator.of(context).maybePop(),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Text(
                            'Free Oracle server',
                            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: -.6, color: Palette.ink),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'One Always Free VM = your own private exit IP. Fill these in and the commands update.',
                      style: TextStyle(color: Palette.ink2, fontSize: 14, height: 1.45),
                    ),
                    const SizedBox(height: 14),
                    Glass(
                      radius: 24,
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          GlassField(
                            controller: _ip,
                            label: 'VM public IP',
                            hint: '152.67.10.20',
                            keyboardType: TextInputType.url,
                            onChanged: (_) => setState(() {}),
                          ),
                          const SizedBox(height: 10),
                          GlassField(
                            controller: _key,
                            label: 'SSH key file (on your computer)',
                            hint: '~/Downloads/ssh-key.key',
                            onChanged: (_) => setState(() {}),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    for (var i = 0; i < steps.length; i++) ...[
                      _StepCard(n: i + 1, step: steps[i]),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StepCard extends StatelessWidget {
  const _StepCard({required this.n, required this.step});
  final int n;
  final _Step step;

  @override
  Widget build(BuildContext context) {
    final cmd = step.cmd;
    return Glass(
      radius: 24,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: [fade(Palette.violet, .85), fade(Palette.cyan, .6)]),
              border: Border.all(color: fade(Colors.white, .45)),
            ),
            child: Text('$n', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: Colors.white)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(step.title, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: Palette.ink)),
                const SizedBox(height: 5),
                Text(step.body, style: const TextStyle(fontSize: 13, color: Palette.ink2, height: 1.45)),
                if (cmd != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                    decoration: BoxDecoration(
                      color: fade(Colors.black, .30),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: fade(Colors.white, .08)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: SelectableText(
                            cmd,
                            style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: Color(0xFFD8E2FF), height: 1.5),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Copy',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.copy_rounded, size: 18, color: Palette.ink2),
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: cmd));
                            if (context.mounted) showGlassToast(context, 'Copied.', tint: Palette.ok);
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

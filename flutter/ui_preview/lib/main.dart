import 'package:flutter/material.dart';

import 'package:rustdesk_ui/device_card.dart';
import 'package:rustdesk_ui/rustdesk_ui.dart';
import 'package:rustdesk_ui/workspace_navigation.dart';

void main() => runApp(const RustDeskPreview());

/// A visual catalog, not a replacement runtime: all data stays in this process.
class RustDeskPreview extends StatefulWidget {
  const RustDeskPreview({super.key});

  @override
  State<RustDeskPreview> createState() => _RustDeskPreviewState();
}

class _RustDeskPreviewState extends State<RustDeskPreview> {
  bool dark = false;
  bool mobile = false;

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'RustDesk UI preview',
        theme: WorkspaceStyle.apply(ThemeData(useMaterial3: false)),
        darkTheme: WorkspaceStyle.apply(ThemeData.dark(useMaterial3: false)),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        home: Builder(builder: (context) {
          return Scaffold(
            appBar: AppBar(
              toolbarHeight: 44,
              title: const Text('RustDesk / UI preview',
                  style: TextStyle(fontSize: 14)),
              actions: [
                IconButton(
                  tooltip: mobile ? 'Desktop layout' : 'Phone layout',
                  onPressed: () => setState(() => mobile = !mobile),
                  icon: Icon(mobile
                      ? Icons.desktop_windows_outlined
                      : Icons.phone_iphone_rounded),
                ),
                IconButton(
                  tooltip: dark ? 'Light appearance' : 'Dark appearance',
                  onPressed: () => setState(() => dark = !dark),
                  icon: Icon(dark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined),
                ),
                const SizedBox(width: 12),
              ],
            ),
            body: Center(
              child: Container(
                constraints:
                    BoxConstraints(maxWidth: mobile ? 390 : double.infinity),
                decoration: BoxDecoration(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  border: mobile
                      ? Border.symmetric(
                          vertical:
                              BorderSide(color: Theme.of(context).dividerColor))
                      : null,
                ),
                child: const PreviewWorkspace(),
              ),
            ),
          );
        }),
      );
}

class PreviewWorkspace extends StatefulWidget {
  const PreviewWorkspace({super.key});

  @override
  State<PreviewWorkspace> createState() => _PreviewWorkspaceState();
}

class _PreviewWorkspaceState extends State<PreviewWorkspace> {
  int selected = 0;
  bool notifications = true;
  bool clipboard = true;
  String query = '';
  final remoteId = TextEditingController();
  final searchController = TextEditingController();
  final form = GlobalKey<FormState>();

  static const devices = [
    (
      'Studio Mac',
      '842 193 506',
      'macOS',
      'owner@studio-mac',
      Icons.laptop_mac_rounded,
      true,
      true,
    ),
    (
      'Office workstation',
      '625 048 319',
      'Windows',
      'dev@office-pc',
      Icons.window_outlined,
      true,
      false,
    ),
    (
      'Living room PC',
      '317 926 084',
      'Linux',
      'media@living-room',
      Icons.terminal_rounded,
      false,
      false,
    ),
  ];

  @override
  void dispose() {
    remoteId.dispose();
    searchController.dispose();
    super.dispose();
  }

  void previewAction([String? modeLabel]) =>
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(modeLabel == null
                ? 'UI preview only — no remote connection is made.'
                : 'UI preview only — $modeLabel does not start a real session.')),
      );

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        final compact = constraints.maxWidth < 720;
        final screen = selected == 2
            ? settings()
            : selected == 1 && !compact
                ? identity()
                : compact
                    ? directory()
                    : composer();
        final body = ListView(
            padding: EdgeInsets.symmetric(
                horizontal: compact ? 16 : 24, vertical: compact ? 12 : 18),
            children: [screen]);
        if (!compact) {
          return WorkspaceNavigation(
              brand: 'RustDesk',
              mark: Image.asset('assets/rustdesk-mark.webp',
                  package: 'rustdesk_ui', filterQuality: FilterQuality.medium),
              destinations: const [
                WorkspaceDestination('Connection', Icons.north_east_rounded),
                WorkspaceDestination('Your Desktop', Icons.laptop_mac_rounded),
              ],
              current: selected,
              onSelect: (i) => setState(() => selected = i),
              settings: 'Settings',
              onSettings: () => setState(() => selected = 2),
              child: body);
        }
        return Column(children: [
          Expanded(child: body),
          if (selected != 2)
            Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                        minimumSize: const Size.fromHeight(46)),
                    onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        constraints: const BoxConstraints(maxWidth: 390),
                        builder: (context) => SafeArea(
                            child: SingleChildScrollView(
                                padding: EdgeInsets.fromLTRB(
                                    16,
                                    16,
                                    16,
                                    16 +
                                        MediaQuery.viewInsetsOf(context)
                                            .bottom),
                                child: formPanel(onSubmit: () {
                                  Navigator.of(context).pop();
                                  previewAction();
                                })))),
                    icon: const Icon(Icons.north_east_rounded),
                    label: const Text('Connect'))),
          Container(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            child: BottomNavigationBar(
                currentIndex: selected == 2 ? 1 : 0,
                onTap: (i) => setState(() => selected = i == 1 ? 2 : 0),
                items: const [
                  BottomNavigationBarItem(
                      icon: Icon(Icons.devices_outlined), label: 'Connection'),
                  BottomNavigationBarItem(
                      icon: Icon(Icons.tune_rounded), label: 'Settings')
                ]),
          ),
        ]);
      });

  Widget identity() => Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: WorkspacePanel(
            padding: const EdgeInsets.all(20),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const WorkspaceIcon(icon: Icons.laptop_mac_outlined, size: 40),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Your desktop',
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 2),
                      muted('Share your ID to get support.', size: 12),
                    ],
                  ),
                ),
              ]),
              const SizedBox(height: 22),
              muted('YOUR ID', size: 11),
              const SizedBox(height: 6),
              Row(children: [
                const Expanded(
                  child: SelectableText('701 286 493',
                      style: TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 22,
                          letterSpacing: .6,
                          fontWeight: FontWeight.w600)),
                ),
                IconButton(
                  tooltip: 'Copy ID',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.copy_rounded,
                      size: 18, color: Theme.of(context).hintColor),
                  onPressed: () => ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                          'UI preview only — sample ID is not copied to clipboard.'),
                    ),
                  ),
                ),
              ]),
              const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Divider(height: 1)),
              muted('ONE-TIME PASSWORD', size: 11),
              const SizedBox(height: 6),
              const Text('• • • • • •',
                  style: TextStyle(fontSize: 20, letterSpacing: 2)),
            ]),
          ),
        ),
      );

  Widget composer() =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        formPanel(),
        const SizedBox(height: 24),
        Row(
          children: [
            Expanded(
              child: Text('Recent sessions',
                  style: Theme.of(context).textTheme.titleLarge),
            ),
            SizedBox(
              width: 220,
              child: TextField(
                controller: searchController,
                decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search devices',
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    suffixIcon: query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear',
                            icon: const Icon(Icons.close_rounded, size: 16),
                            onPressed: () {
                              searchController.clear();
                              setState(() => query = '');
                            },
                          ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 10)),
                onChanged: (value) => setState(() => query = value),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final device in devices.where(
            (device) => device.$1.toLowerCase().contains(query.toLowerCase())))
          deviceRow(device),
        if (devices.every(
            (device) => !device.$1.toLowerCase().contains(query.toLowerCase())))
          Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                  child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  muted('No matching devices'),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () {
                      searchController.clear();
                      setState(() => query = '');
                    },
                    child: const Text('Clear'),
                  ),
                ],
              ))),
      ]);

  Widget formPanel({VoidCallback? onSubmit}) {
    void submit([String? modeLabel]) {
      if (form.currentState!.validate()) {
        if (modeLabel != null) {
          previewAction(modeLabel);
        } else {
          (onSubmit ?? previewAction)();
        }
      }
    }

    const startRadius = BorderRadiusDirectional.horizontal(
      start: Radius.circular(10),
    );
    const endRadius = BorderRadiusDirectional.horizontal(
      end: Radius.circular(10),
    );
    const modeChoices = [
      ('Transfer file', Icons.folder_outlined),
      ('Terminal', Icons.terminal_rounded),
      ('View camera', Icons.videocam_outlined),
      ('TCP tunneling', Icons.swap_horiz_rounded),
    ];

    return ConnectionPanel(
        title: 'Remote ID',
        controls: Form(
            key: form,
            child: LayoutBuilder(builder: (context, bounds) {
              final theme = Theme.of(context);
              final input = ValueListenableBuilder<TextEditingValue>(
                valueListenable: remoteId,
                builder: (_, value, __) => TextFormField(
                    controller: remoteId,
                    style: const TextStyle(fontSize: 14, height: 1.25),
                    decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Enter remote ID',
                        border: const OutlineInputBorder(),
                        prefixIcon: const Icon(Icons.tag_rounded, size: 18),
                        prefixIconConstraints:
                            const BoxConstraints(minWidth: 40, minHeight: 44),
                        suffixIcon: value.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: 'Clear',
                                icon: const Icon(Icons.close_rounded, size: 16),
                                onPressed: () => remoteId.clear(),
                              ),
                        suffixIconConstraints:
                            const BoxConstraints(minWidth: 36, minHeight: 44),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 13)),
                    validator: (value) => value == null || value.trim().isEmpty
                        ? 'Enter a remote ID'
                        : null,
                    onFieldSubmitted: (_) => submit()),
              );
              final primary = ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  fixedSize: const Size.fromHeight(44),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  elevation: 0,
                  shape: const RoundedRectangleBorder(borderRadius: startRadius),
                ),
                onPressed: submit,
                icon: const Icon(Icons.north_east_rounded, size: 18),
                label: const Text('Connect'),
              );
              final menuTrigger = Material(
                color: WorkspaceStyle.blue,
                borderRadius: endRadius,
                child: PopupMenuButton<String>(
                  tooltip: 'More connection modes',
                  offset: const Offset(0, 48),
                  onSelected: submit,
                  itemBuilder: (_) => [
                    for (final choice in modeChoices)
                      PopupMenuItem<String>(
                        value: choice.$1,
                        child: Row(
                          children: [
                            Icon(choice.$2, size: 16, color: theme.hintColor),
                            const SizedBox(width: 10),
                            Text(choice.$1),
                          ],
                        ),
                      ),
                  ],
                  child: SizedBox(
                    width: 34,
                    height: 44,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: theme.colorScheme.onPrimary,
                    ),
                  ),
                ),
              );
              final action = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  bounds.maxWidth >= 330 ? primary : Expanded(child: primary),
                  Container(
                    width: 1,
                    height: 44,
                    color: WorkspaceStyle.blue,
                    alignment: Alignment.center,
                    child: Container(
                      width: 1,
                      height: 20,
                      color: Colors.white.withOpacity(0.28),
                    ),
                  ),
                  menuTrigger,
                ],
              );
              if (bounds.maxWidth >= 330) {
                return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: input),
                      const SizedBox(width: 8),
                      action
                    ]);
              }
              return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [input, const SizedBox(height: 8), action]);
            })));
  }

  Widget deviceRow(
      (String, String, String, String, IconData, bool, bool) device) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        onTap: previewAction,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: DeviceCard(
            name: device.$1,
            remoteId: device.$2,
            platform: device.$3,
            details: device.$4,
            platformIcon: device.$5,
            online: device.$6,
            passwordSaved: device.$7,
            status: device.$6 ? 'Online' : 'Offline',
            actions: [
              IconButton(
                tooltip: 'Transfer file',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.folder_outlined, size: 18),
                onPressed: previewAction,
              ),
              IconButton(
                tooltip: 'Open',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_outward_rounded, size: 18),
                onPressed: previewAction,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget directory() =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const WorkspaceHeading(title: 'Accessible devices'),
        const SizedBox(height: 20),
        TextField(
          controller: searchController,
          decoration: InputDecoration(
              hintText: 'Search devices',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close_rounded, size: 16),
                      onPressed: () {
                        searchController.clear();
                        setState(() => query = '');
                      },
                    )),
          onChanged: (value) => setState(() => query = value),
        ),
        const SizedBox(height: 16),
        for (final device in devices.where(
            (device) => device.$1.toLowerCase().contains(query.toLowerCase())))
          deviceRow(device),
        if (devices.every(
            (device) => !device.$1.toLowerCase().contains(query.toLowerCase())))
          Padding(
              padding: const EdgeInsets.all(24),
              child: Center(
                  child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  muted('No matching devices'),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () {
                      searchController.clear();
                      setState(() => query = '');
                    },
                    child: const Text('Clear'),
                  ),
                ],
              ))),
        const SizedBox(height: 16),
        Row(children: [
          const Icon(Icons.info_outline_rounded,
              size: 15, color: WorkspaceStyle.muted),
          const SizedBox(width: 8),
          Expanded(
              child: muted(
                  'Sample data · This preview does not connect to devices.',
                  size: 11)),
        ]),
      ]);

  Widget settings() => Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const WorkspaceHeading(title: 'Settings'),
            const SizedBox(height: 20),
            Text('Preferences', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            WorkspacePanel(
                padding: EdgeInsets.zero,
                child: Column(children: [
                  SwitchListTile.adaptive(
                    secondary: const WorkspaceIconTile(
                      icon: Icons.notifications_none_rounded,
                      color: WorkspaceStyle.red,
                    ),
                    title: const Text('Notifications'),
                    subtitle: const Text('Keep up with incoming requests'),
                    value: notifications,
                    activeColor: WorkspaceStyle.accent,
                    onChanged: (value) => setState(() => notifications = value),
                  ),
                  const Divider(height: 1, indent: 16, endIndent: 16),
                  SwitchListTile.adaptive(
                    secondary: const WorkspaceIconTile(
                      icon: Icons.content_paste_rounded,
                      color: WorkspaceStyle.indigo,
                    ),
                    title: const Text('Clipboard sharing'),
                    subtitle: const Text('Copy and paste between devices'),
                    value: clipboard,
                    activeColor: WorkspaceStyle.accent,
                    onChanged: (value) => setState(() => clipboard = value),
                  ),
                ])),
            const SizedBox(height: 20),
            WorkspacePanel(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                  const WorkspaceIcon(icon: Icons.science_outlined, size: 40),
                  const SizedBox(width: 14),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text('UI preview',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 4),
                        muted(
                            'These switches demonstrate UI states only. RustDesk preferences and remote sessions are unchanged.'),
                      ])),
                ])),
          ]),
        ),
      );

  Widget muted(String text, {double size = 13}) => Text(text,
      style: TextStyle(
          color: Theme.of(context).hintColor, fontSize: size, height: 1.5));
}

// main window right pane

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_hbb/common/widgets/workspace.dart';
import 'package:flutter/material.dart';
import 'package:rustdesk_ui/desktop.dart';
import 'package:flutter_hbb/common/widgets/connection_page_title.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/widgets/popup_menu.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'package:window_manager/window_manager.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/peer_tab_model.dart';

import '../../common.dart';
import '../../common/brand_links.dart';
import '../../common/formatter/id_formatter.dart';
import '../../common/widgets/login.dart';
import '../../common/widgets/peer_card.dart';
import '../../common/widgets/peer_tab_page.dart';
import '../../common/widgets/autocomplete.dart';
import '../../models/platform_model.dart';
import '../../desktop/widgets/material_mod_popup_menu.dart' as mod_menu;

class OnlineStatusWidget extends StatefulWidget {
  const OnlineStatusWidget(
      {Key? key, this.onSvcStatusChanged, this.compact = false})
      : super(key: key);

  final VoidCallback? onSvcStatusChanged;
  final bool compact;

  @override
  State<OnlineStatusWidget> createState() => _OnlineStatusWidgetState();
}

/// State for the connection page.
class _OnlineStatusWidgetState extends State<OnlineStatusWidget> {
  final _svcStopped = Get.find<RxBool>(tag: 'stop-service');
  final _svcIsUsingPublicServer = true.obs;
  Timer? _updateTimer;

  double get em => widget.compact ? 11.0 : 14.0;
  double? get height => bind.isIncomingOnly() ? null : em * 3;

  void onUsePublicServerGuide() {
    final url = BrandLinks.pricingUrl;
    canLaunchUrlString(url).then((can) {
      if (can) {
        launchUrlString(url);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _updateTimer = periodic_immediate(Duration(seconds: 1), () async {
      updateStatus();
    });
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isIncomingOnly = bind.isIncomingOnly();
    if (widget.compact) {
      return Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
          child: LayoutBuilder(
              builder: (_, bounds) => Obx(() {
                    final ready = !_svcStopped.value &&
                        stateGlobal.svcStatus.value == SvcStatus.ready;
                    final guide = ready && _svcIsUsingPublicServer.value;
                    final color = ready
                        ? WorkspaceStyle.success(context)
                        : _svcStopped.value ||
                                stateGlobal.svcStatus.value ==
                                    SvcStatus.connecting
                            ? WorkspaceStyle.warning(context)
                            : WorkspaceStyle.danger(context);
                    if (bounds.maxWidth < 80) {
                      return IconButton(
                          tooltip: guide
                              ? translate('setup_server_tip')
                              : _buildConnStatusMsg().data,
                          onPressed: _svcStopped.value
                              ? () => start_service(true)
                              : guide
                                  ? onUsePublicServerGuide
                                  : null,
                          icon: Icon(Icons.circle, size: 6, color: color));
                    }
                    return Row(children: [
                      Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle, color: color)),
                      const SizedBox(width: 7),
                      Expanded(child: _buildConnStatusMsg()),
                      if (_svcStopped.value)
                        IconButton(
                            tooltip: translate('Start service'),
                            icon:
                                const Icon(Icons.play_arrow_rounded, size: 16),
                            onPressed: () => start_service(true)),
                      if (guide)
                        IconButton(
                            tooltip: translate('setup_server_tip'),
                            icon: const Icon(Icons.info_outline_rounded,
                                size: 14),
                            onPressed: onUsePublicServerGuide),
                    ]);
                  })));
    }
    startServiceWidget() => Offstage(
          offstage: !_svcStopped.value,
          child: InkWell(
                  onTap: () async {
                    await start_service(true);
                  },
                  child: Text(translate("Start service"),
                      style: TextStyle(
                          decoration: TextDecoration.underline, fontSize: em)))
              .marginOnly(left: em),
        );

    setupServerWidget() => Flexible(
          child: Offstage(
            offstage: !(!_svcStopped.value &&
                stateGlobal.svcStatus.value == SvcStatus.ready &&
                _svcIsUsingPublicServer.value),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(', ', style: TextStyle(fontSize: em)),
                Flexible(
                  child: InkWell(
                    onTap: onUsePublicServerGuide,
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            translate('setup_server_tip'),
                            style: TextStyle(
                                decoration: TextDecoration.underline,
                                fontSize: em),
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              ],
            ),
          ),
        );

    basicWidget() => Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              height: 8,
              width: 8,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                color: _svcStopped.value ||
                        stateGlobal.svcStatus.value == SvcStatus.connecting
                    ? WorkspaceStyle.warning(context)
                    : (stateGlobal.svcStatus.value == SvcStatus.ready
                        ? WorkspaceStyle.success(context)
                        : WorkspaceStyle.danger(context)),
              ),
            ).marginSymmetric(horizontal: em),
            Container(
              width: isIncomingOnly ? 226 : null,
              child: _buildConnStatusMsg(),
            ),
            // stop
            if (!isIncomingOnly) startServiceWidget(),
            // ready && public
            // No need to show the guide if is custom client.
            if (!isIncomingOnly) setupServerWidget(),
          ],
        );

    return Container(
      height: height,
      child: Obx(() => isIncomingOnly
          ? Column(
              children: [
                basicWidget(),
                Align(
                        child: startServiceWidget(),
                        alignment: Alignment.centerLeft)
                    .marginOnly(top: 2.0, left: 22.0),
              ],
            )
          : basicWidget()),
    ).paddingOnly(right: isIncomingOnly ? 8 : 0);
  }

  Text _buildConnStatusMsg() {
    if (widget.onSvcStatusChanged != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onSvcStatusChanged?.call();
      });
    }
    return Text(
      _svcStopped.value
          ? translate("Service is not running")
          : stateGlobal.svcStatus.value == SvcStatus.connecting
              ? translate("connecting_status")
              : stateGlobal.svcStatus.value == SvcStatus.notReady
                  ? translate("not_ready_status")
                  : translate('Ready'),
      style: TextStyle(fontSize: em),
      maxLines: widget.compact ? 2 : null,
      overflow: widget.compact ? TextOverflow.ellipsis : null,
    );
  }

  updateStatus() async {
    final status =
        jsonDecode(await bind.mainGetConnectStatus()) as Map<String, dynamic>;
    final statusNum = status['status_num'] as int;
    if (statusNum == 0) {
      stateGlobal.svcStatus.value = SvcStatus.connecting;
    } else if (statusNum == -1) {
      stateGlobal.svcStatus.value = SvcStatus.notReady;
    } else if (statusNum == 1) {
      stateGlobal.svcStatus.value = SvcStatus.ready;
    } else {
      stateGlobal.svcStatus.value = SvcStatus.notReady;
    }
    _svcIsUsingPublicServer.value = await bind.mainIsUsingPublicServer();
    try {
      stateGlobal.videoConnCount.value = status['video_conn_count'] as int;
    } catch (_) {}
  }
}

/// Connection page for connecting to a remote peer.
class ConnectionPage extends StatefulWidget {
  const ConnectionPage(
      {Key? key,
      this.devicesOnly = false,
      this.notices,
      this.localIdentity,
      this.workspaceTitle})
      : super(key: key);
  final bool devicesOnly;
  final Widget? localIdentity;
  final Widget? notices;
  final String? workspaceTitle;

  @override
  State<ConnectionPage> createState() => _ConnectionPageState();
}

/// State for the connection page.
class _ConnectionPageState extends State<ConnectionPage>
    with SingleTickerProviderStateMixin, WindowListener {
  /// Controller for the id input bar.
  final _idController = IDTextEditingController();

  final RxBool _idInputFocused = false.obs;
  final FocusNode _idFocusNode = FocusNode();
  final TextEditingController _idEditingController = TextEditingController();

  void _connectSelectedPeer(Peer peer, PeerTabIndex tab) =>
      connectInPeerTab(context, peer, tab, useDeviceDefault: true);

  bool isWindowMinimized = false;

  final AllPeersLoader _allPeersLoader = AllPeersLoader();

  // https://github.com/flutter/flutter/issues/157244
  Iterable<Peer> _autocompleteOpts = [];
  double _idFieldWidth = 420;

  final _menuOpen = false.obs;

  @override
  void initState() {
    super.initState();
    _allPeersLoader.init(setState);
    _idFocusNode.addListener(onFocusChanged);
    if (_idController.text.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final lastRemoteId = await bind.mainGetLastRemoteId();
        if (lastRemoteId != _idController.id) {
          setState(() {
            _idController.id = lastRemoteId;
          });
        }
      });
    }
    Get.put<TextEditingController>(_idEditingController);
    Get.put<IDTextEditingController>(_idController);
    windowManager.addListener(this);
  }

  @override
  void dispose() {
    _idController.dispose();
    windowManager.removeListener(this);
    _allPeersLoader.clear();
    _idFocusNode.removeListener(onFocusChanged);
    _idFocusNode.dispose();
    _idEditingController.dispose();
    if (Get.isRegistered<IDTextEditingController>()) {
      Get.delete<IDTextEditingController>();
    }
    if (Get.isRegistered<TextEditingController>()) {
      Get.delete<TextEditingController>();
    }
    super.dispose();
  }

  @override
  void onWindowEvent(String eventName) {
    super.onWindowEvent(eventName);
    if (eventName == 'minimize') {
      isWindowMinimized = true;
    } else if (eventName == 'maximize' || eventName == 'restore') {
      if (isWindowMinimized && isWindows) {
        // windows can't update when minimized.
        Get.forceAppUpdate();
      }
      isWindowMinimized = false;
    }
  }

  @override
  void onWindowEnterFullScreen() {
    // Remove edge border by setting the value to zero.
    stateGlobal.resizeEdgeSize.value = 0;
  }

  @override
  void onWindowLeaveFullScreen() {
    // Restore edge border to default edge size.
    stateGlobal.resizeEdgeSize.value = stateGlobal.isMaximized.isTrue
        ? kMaximizeEdgeSize
        : windowResizeEdgeSize;
  }

  @override
  void onWindowClose() {
    super.onWindowClose();
    bind.mainOnMainWindowClose();
  }

  void onFocusChanged() {
    _idInputFocused.value = _idFocusNode.hasFocus;
    if (_idFocusNode.hasFocus) {
      if (_allPeersLoader.needLoad) {
        _allPeersLoader.getAllPeers();
      }

      final textLength = _idEditingController.value.text.length;
      // Select all to facilitate removing text, just following the behavior of address input of chrome.
      _idEditingController.selection =
          TextSelection(baseOffset: 0, extentOffset: textLength);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isOutgoingOnly = bind.isOutgoingOnly();
    if (usesWorkspaceStyle) {
      final title = widget.devicesOnly ? 'Accessible devices' : 'Connection';
      return CustomScrollView(slivers: [
        SliverToBoxAdapter(
            child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                child: Text(widget.workspaceTitle ?? translate(title),
                    style: Theme.of(context)
                        .textTheme
                        .headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w700)))),
        SliverToBoxAdapter(
            child: widget.devicesOnly
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 1120),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  LayoutBuilder(builder: (context, bounds) {
                                    final form =
                                        _buildRemoteIDTextField(context);
                                    if (bounds.maxWidth < 860 ||
                                        widget.localIdentity == null) {
                                      return form;
                                    }
                                    return Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(child: form),
                                        const SizedBox(width: 12),
                                        SizedBox(
                                            width: 238,
                                            child: widget.localIdentity),
                                      ],
                                    );
                                  }),
                                  if (widget.notices != null) widget.notices!,
                                  _buildRequireLoginNotice(context),
                                ]))),
                  )),
        SliverFillRemaining(
            hasScrollBody: true,
            child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
                child: ConnectionPeerList(
                    onConnect: widget.devicesOnly ? null : _connectSelectedPeer,
                    child: const PeerTabPage()))),
      ]);
    }
    return Column(
      children: [
        Expanded(
            child: Column(
          children: [
            WorkspaceHeading(
              title: translate('Connection'),
              subtitle: translate('Control Remote Desktop'),
              trailing: const WorkspaceIcon(icon: Icons.devices_rounded),
            ).paddingOnly(top: 28, bottom: 24, right: 24),
            Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: _buildRemoteIDTextField(context))
                .paddingOnly(right: 24),
            const SizedBox(height: 24),
            Expanded(child: PeerTabPage()),
          ],
        ).paddingOnly(left: 24)),
        if (!isOutgoingOnly) const Divider(height: 1),
        if (!isOutgoingOnly) OnlineStatusWidget()
      ],
    );
  }

  Widget _buildRequireLoginNotice(BuildContext context) {
    return Obx(() {
      final policy = gFFI.userModel.serverPolicy.value;
      if (isWeb ||
          !policy.requireLogin ||
          gFFI.userModel.isLogin ||
          bind.isDisableAccount()) {
        return const SizedBox.shrink();
      }
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.withOpacity(0.55),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: colors.outlineVariant.withOpacity(0.7),
            ),
          ),
          child: Row(
            children: [
              Icon(Icons.lock_outline_rounded,
                  size: 18, color: colors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  translate(
                      'Please sign in to connect through this ID server'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurface,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.tonal(
                onPressed: () => loginDialog(),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 14, vertical: 8),
                ),
                child: Text(translate('Login')),
              ),
            ],
          ),
        ),
      );
    });
  }

  /// Callback for the connect button.
  /// Connects to the selected peer.
  void onConnect(
      {bool isFileTransfer = false,
      bool isViewCamera = false,
      bool isTerminal = false,
      bool isTcpTunneling = false}) {
    var id = _idController.id;
    connect(context, id,
        isFileTransfer: isFileTransfer,
        isViewCamera: isViewCamera,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling);
  }

  MenuEntrySubMenu<String> _requestApprovalMenu(BuildContext context) {
    MenuEntryButton<String> action(String title,
            {bool isFileTransfer = false,
            bool isViewCamera = false,
            bool isTerminal = false,
            bool isTcpTunneling = false}) =>
        MenuEntryButton<String>(
          childBuilder: (style) => Text(translate(title), style: style),
          proc: () => connect(context, _idController.id,
              loginMethod: 'request-approval',
              isFileTransfer: isFileTransfer,
              isViewCamera: isViewCamera,
              isTerminal: isTerminal,
              isTcpTunneling: isTcpTunneling),
          padding: EdgeInsets.symmetric(horizontal: kDesktopMenuPadding.left),
          dismissOnClicked: true,
        );

    return MenuEntrySubMenu<String>(
      text: translate('Request approval'),
      dismissParentOnCanceled: true,
      padding: EdgeInsets.symmetric(horizontal: kDesktopMenuPadding.left),
      arrowScale: MenuConfig.iconScale,
      entries: [
        action('Connect'),
        action('Transfer file', isFileTransfer: true),
        action('View camera', isViewCamera: true),
        action('${translate('Terminal')} (beta)', isTerminal: true),
        if (isDesktop) action('TCP tunneling', isTcpTunneling: true),
      ],
    );
  }

  /// UI for the remote ID TextField.
  /// Search for a peer.
  Widget _buildRemoteIDTextField(BuildContext context) {
    final field = Row(
      children: [
        Expanded(
            child: RawAutocomplete<Peer>(
          optionsBuilder: (TextEditingValue textEditingValue) {
            if (textEditingValue.text == '') {
              _autocompleteOpts = const Iterable<Peer>.empty();
            } else if (_allPeersLoader.peers.isEmpty &&
                !_allPeersLoader.isPeersLoaded) {
              Peer emptyPeer = Peer(
                id: '',
                username: '',
                hostname: '',
                alias: '',
                platform: '',
                tags: [],
                hash: '',
                password: '',
                forceAlwaysRelay: false,
                rdpPort: '',
                rdpUsername: '',
                loginName: '',
                device_group_name: '',
                note: '',
              );
              _autocompleteOpts = [emptyPeer];
            } else {
              String textWithoutSpaces =
                  textEditingValue.text.replaceAll(" ", "");
              if (int.tryParse(textWithoutSpaces) != null) {
                textEditingValue = TextEditingValue(
                  text: textWithoutSpaces,
                  selection: textEditingValue.selection,
                );
              }
              String textToFind = textEditingValue.text.toLowerCase();
              _autocompleteOpts = _allPeersLoader.peers
                  .where((peer) =>
                      peer.id.toLowerCase().contains(textToFind) ||
                      peer.username.toLowerCase().contains(textToFind) ||
                      peer.hostname.toLowerCase().contains(textToFind) ||
                      peer.alias.toLowerCase().contains(textToFind))
                  .toList();
              _allPeersLoader.queryOnlines(_autocompleteOpts);
            }
            return _autocompleteOpts;
          },
          focusNode: _idFocusNode,
          textEditingController: _idEditingController,
          fieldViewBuilder: (
            BuildContext context,
            TextEditingController fieldTextEditingController,
            FocusNode fieldFocusNode,
            VoidCallback onFieldSubmitted,
          ) {
            updateTextAndPreserveSelection(
                fieldTextEditingController, _idController.text);
            return LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth.isFinite && constraints.maxWidth > 0) {
                  _idFieldWidth = constraints.maxWidth;
                }
                return TextField(
                  autocorrect: false,
                  enableSuggestions: false,
                  keyboardType: TextInputType.visiblePassword,
                  focusNode: fieldFocusNode,
                  style: TextStyle(
                    fontFamily: usesWorkspaceStyle ? 'monospace' : 'WorkSans',
                    fontSize: usesWorkspaceStyle ? 15 : 22,
                    height: 1.4,
                  ),
                  maxLines: 1,
                  cursorColor: Theme.of(context).textTheme.titleLarge?.color,
                  decoration: InputDecoration(
                      filled: usesWorkspaceStyle,
                      fillColor: usesWorkspaceStyle
                          ? WorkspaceStyle.well(context)
                          : null,
                      prefixIcon: usesWorkspaceStyle
                          ? Icon(Icons.arrow_forward_rounded,
                              size: 18,
                              color: Theme.of(context).colorScheme.primary)
                          : null,
                      suffixIcon: usesWorkspaceStyle
                          ? ValueListenableBuilder<TextEditingValue>(
                              valueListenable: fieldTextEditingController,
                              builder: (_, value, __) => value.text.isEmpty
                                  ? const SizedBox.shrink()
                                  : IconButton(
                                      tooltip: translate('Clear'),
                                      splashRadius: 16,
                                      icon: Icon(Icons.close_rounded,
                                          size: 16,
                                          color: Theme.of(context).hintColor),
                                      onPressed: () {
                                        setState(() {
                                          _idController.clear();
                                          fieldTextEditingController.clear();
                                        });
                                        fieldFocusNode.requestFocus();
                                      },
                                    ),
                            )
                          : null,
                      counterText: '',
                      hintText: translate(usesWorkspaceStyle
                          ? 'Enter remote ID or device name…'
                          : 'Enter Remote ID'),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 15, vertical: 13)),
                  controller: fieldTextEditingController,
                  inputFormatters: [IDTextInputFormatter()],
                  onChanged: (v) {
                    _idController.id = v;
                  },
                  onSubmitted: (_) {
                    onConnect();
                  },
                ).workaroundFreezeLinuxMint();
              },
            );
          },
          onSelected: (option) {
            setState(() {
              _idController.id = option.id;
              FocusScope.of(context).unfocus();
            });
          },
          optionsViewBuilder: (BuildContext context,
              AutocompleteOnSelected<Peer> onSelected, Iterable<Peer> options) {
            options = _autocompleteOpts;
            double maxHeight = options.length * 50;
            if (options.length == 1) {
              maxHeight = 52;
            } else if (options.length == 3) {
              maxHeight = 146;
            } else if (options.length == 4) {
              maxHeight = 193;
            }
            maxHeight = maxHeight.clamp(0, 200);
            final dropdownWidth = _idFieldWidth.isFinite && _idFieldWidth > 0
                ? _idFieldWidth.clamp(280.0, 640.0)
                : (MediaQuery.sizeOf(context).width - 80).clamp(280.0, 460.0);
            final listChild = _allPeersLoader.peers.isEmpty &&
                    !_allPeersLoader.isPeersLoaded
                ? const SizedBox(
                    height: 80,
                    child: Center(
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                      ),
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: ListView.builder(
                      padding: EdgeInsets.zero,
                      itemCount: options.length,
                      itemBuilder: (itemContext, index) {
                        final peer = options.elementAt(index);
                        final highlighted =
                            AutocompleteHighlightedOption.of(itemContext) ==
                                index;
                        return DecoratedBox(
                          decoration: BoxDecoration(
                            color: highlighted
                                ? Theme.of(itemContext).hoverColor
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: AutocompletePeerTile(
                            onSelect: () => onSelected(peer),
                            peer: peer,
                          ),
                        );
                      },
                    ),
                  );

            return Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: DesktopOverlaySurface(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: maxHeight,
                      maxWidth: dropdownWidth,
                    ),
                    child: listChild,
                  ),
                ),
              ),
            );
          },
        )),
      ],
    );
    Future<void> openModeMenu(BuildContext btnContext) async {
      final box = btnContext.findRenderObject() as RenderBox?;
      final pos = box != null
          ? box.localToGlobal(box.size.bottomLeft(Offset.zero))
          : Offset.zero;
      _menuOpen.value = true;
      await mod_menu
          .showMenu(
            context: btnContext,
            position:
                RelativeRect.fromLTRB(pos.dx, pos.dy + 4, pos.dx, pos.dy + 4),
            items: [
              if (usesWorkspaceStyle)
                (
                  'Control Remote Desktop',
                  Icons.desktop_windows_outlined,
                  () => onConnect(),
                ),
              (
                'Transfer file',
                Icons.folder_open_rounded,
                () => onConnect(isFileTransfer: true),
              ),
              (
                '${translate('Terminal')} (beta)',
                Icons.terminal_rounded,
                () => onConnect(isTerminal: true),
              ),
              (
                'View camera',
                Icons.videocam_outlined,
                () => onConnect(isViewCamera: true),
              ),
              // `connect` routes this through the
              // desktop path only; the peer card gates
              // it the same way.
              if (isDesktop)
                (
                  'TCP tunneling',
                  Icons.lan_outlined,
                  () => onConnect(isTcpTunneling: true),
                ),
            ]
                .map<MenuEntryBase<String>>((e) => MenuEntryButton<String>(
                      childBuilder: (TextStyle? style) => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (usesWorkspaceStyle) ...[
                            Icon(e.$2, size: 15, color: style?.color),
                            const SizedBox(width: 8),
                          ],
                          Text(
                            translate(e.$1),
                            style: style,
                          ),
                        ],
                      ),
                      proc: () => e.$3(),
                      padding: EdgeInsets.symmetric(
                          horizontal: kDesktopMenuPadding.left),
                      dismissOnClicked: true,
                    ))
                .followedBy([
                  MenuEntryDivider<String>(),
                  _requestApprovalMenu(context),
                ])
                .map((e) => e.build(
                    context,
                    const MenuConfig(
                        commonColor: CustomPopupMenuTheme.commonColor,
                        height: CustomPopupMenuTheme.height,
                        dividerHeight: CustomPopupMenuTheme.dividerHeight)))
                .expand((i) => i)
                .toList(),
            elevation: 8,
          )
          .then((_) {
        _menuOpen.value = false;
      });
    }

    final actions = usesWorkspaceStyle
        ? Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SizedBox(
                height: 44,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size(0, 44),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadiusDirectional.horizontal(
                        start: Radius.circular(10),
                      ),
                    ),
                  ),
                  onPressed: () => onConnect(),
                  child: Text(translate("Connect")),
                ),
              ),
              Container(
                width: 1,
                height: 44,
                color: Theme.of(context).colorScheme.primary,
                alignment: Alignment.center,
                child: Container(
                  width: 1,
                  height: 20,
                  color:
                      Theme.of(context).colorScheme.onPrimary.withOpacity(0.24),
                ),
              ),
              Builder(
                builder: (btnContext) {
                  const endRadius = BorderRadiusDirectional.horizontal(
                    end: Radius.circular(10),
                  );
                  return Tooltip(
                    message: translate('More'),
                    child: Material(
                      color: Theme.of(context).colorScheme.primary,
                      borderRadius: endRadius,
                      child: Obx(() => InkWell(
                            hoverColor: WorkspaceStyle.accentHover(context),
                            borderRadius:
                                endRadius.resolve(Directionality.of(context)),
                            onTap: () => openModeMenu(btnContext),
                            child: SizedBox(
                              height: 44,
                              width: 36,
                              child: Center(
                                child: AnimatedRotation(
                                  turns: _menuOpen.value ? 0.5 : 0,
                                  duration: const Duration(milliseconds: 140),
                                  child: Icon(
                                    Icons.keyboard_arrow_down_rounded,
                                    size: 18,
                                    color:
                                        Theme.of(context).colorScheme.onPrimary,
                                  ),
                                ),
                              ),
                            ),
                          )),
                    ),
                  );
                },
              ),
            ],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SizedBox(
                height: 28,
                child: ElevatedButton(
                  onPressed: () => onConnect(),
                  child: Text(translate("Connect")),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                height: 28,
                width: 28,
                decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).dividerColor),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Builder(
                  builder: (btnContext) {
                    final buttonRadius = BorderRadius.circular(8);
                    return Tooltip(
                      message: translate('More'),
                      child: Material(
                        color: Colors.transparent,
                        child: Obx(() => InkWell(
                              borderRadius: buttonRadius,
                              onTap: () => openModeMenu(btnContext),
                              child: Center(
                                child: _menuOpen.value
                                    ? Transform.rotate(
                                        angle: pi,
                                        child: Icon(IconFont.more, size: 14),
                                      )
                                    : Icon(IconFont.more, size: 14),
                              ),
                            )),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
    if (usesWorkspaceStyle) {
      return WorkspacePanel(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child:
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Tooltip(
              message: translate('id_input_tip'),
              child: Text(translate('New Connection'),
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Theme.of(context).hintColor,
                      fontWeight: FontWeight.w600))),
          const SizedBox(height: 10),
          LayoutBuilder(builder: (context, bounds) {
            if (bounds.maxWidth >= 395) {
              return Row(children: [
                Expanded(child: field),
                const SizedBox(width: 10),
                actions
              ]);
            }
            return Column(
                children: [field, const SizedBox(height: 10), actions]);
          }),
        ]),
      );
    }
    final w = Container(
      width: 520,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Theme.of(context).dividerColor)),
      child: Ink(
          child: Column(children: [
        getConnectionPageTitle(context, false).marginOnly(bottom: 15),
        field,
        Padding(padding: const EdgeInsets.only(top: 13), child: actions),
      ])),
    );
    return Container(
        constraints: const BoxConstraints(maxWidth: 600), child: w);
  }
}

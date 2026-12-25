import 'package:flutter/material.dart';

import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../services/update_service.dart';
import '../../widgets/interaction_widgets.dart';
import '../account/account_screen.dart';
import '../course_packs/course_packs_screen.dart';
import '../history/history_screen.dart';
import 'home_screen.dart';

/// Root 4-tab shell featuring circular reveal transitions from the tap origin.
class MainTabShell extends StatefulWidget {
  const MainTabShell({
    super.key,
    required this.onLogout,
    required this.apiClient,
    required this.updateService,
    required this.store,
    this.autoCheckUpdate = false,
  });

  final Future<void> Function() onLogout;
  final ApiClient apiClient;
  final UpdateService updateService;
  final FitRelayStore store;
  final bool autoCheckUpdate;

  @override
  State<MainTabShell> createState() => _MainTabShellState();
}

class _MainTabShellState extends State<MainTabShell> {
  final CircularRevealTabController _tabController =
      CircularRevealTabController();

  @override
  Widget build(BuildContext context) {
    return CircularRevealTabScaffold(
      controller: _tabController,
      tabs: [
        CircularRevealTabItem(
          label: '今天',
          icon: Icons.bolt_outlined,
          activeIcon: Icons.bolt_rounded,
          builder: (_) => HomeScreen(
            onLogout: widget.onLogout,
            apiClient: widget.apiClient,
            updateService: widget.updateService,
            store: widget.store,
            autoCheckUpdate: widget.autoCheckUpdate,
            embeddedInShell: true,
            onSwitchTab: (index) => _tabController.switchTo(index),
          ),
        ),
        CircularRevealTabItem(
          label: '课程',
          icon: Icons.layers_outlined,
          activeIcon: Icons.layers_rounded,
          builder: (_) => CoursePacksScreen(store: widget.store),
        ),
        CircularRevealTabItem(
          label: '记录',
          icon: Icons.timeline_outlined,
          activeIcon: Icons.timeline_rounded,
          builder: (_) => HistoryScreen(store: widget.store),
        ),
        CircularRevealTabItem(
          label: '我的',
          icon: Icons.person_outline_rounded,
          activeIcon: Icons.person_rounded,
          builder: (_) => AccountScreen(
            onLogout: widget.onLogout,
            updateService: widget.updateService,
            store: widget.store,
          ),
        ),
      ],
    );
  }
}

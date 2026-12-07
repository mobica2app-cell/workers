// lib/pages/order_tracking_page.dart
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_html/html.dart' as html;
import '../main.dart';
import '../services/audit_service.dart';
import '../services/sap_service.dart';

class OrderTrackingPage extends StatefulWidget {
  final SAPMainOrder order;

  const OrderTrackingPage({Key? key, required this.order}) : super(key: key);

  @override
  State<OrderTrackingPage> createState() => _OrderTrackingPageState();
}

class _OrderTrackingPageState extends State<OrderTrackingPage> {
  final AuditService _auditService = AuditService(Supabase.instance.client);
  List<Map<String, dynamic>> _auditLogs = [];
  DateTime? _createdIn;
  bool _isLoading = true;
  bool _isRestoring = false;
  final ScrollController _processFlowController = ScrollController();
  // Theme helper getters
  bool get _isDark => Theme.of(context).brightness == Brightness.dark;
  Color get _backgroundColor => _isDark ? const Color(0xFF000000) : const Color(0xFFF8F9FA);
  Color get _surfaceColor => _isDark ? const Color(0xFF121212) : Colors.white;
  Color get _textColor => _isDark ? const Color(0xFFF5F5F5) : const Color(0xFF0F172A);
  Color get _secondaryTextColor => _isDark ? const Color(0xFFAAAAAA) : const Color(0xFF64748B);
  Color get _tertiaryTextColor => _isDark ? const Color(0xFF64748B) : const Color(0xFF45464D);
  Color get _borderColor => _isDark ? const Color(0xFF2A2A2A) : const Color(0xFFE2E8F0);
  Color get _cardColor => _isDark ? const Color(0xFF121212) : Colors.white;

  // Current employee is stored in the same employees_auth table used by
  // LoginPage. LoginPage also stores the logged-in username in browser
  // localStorage as `remembered_username`.
  //
  // We intentionally resolve the employee from employees_auth instead of
  // using Supabase Auth, because this project uses its own employees_auth
  // login system.
  String? _currentUserName;
  String? _currentUserId;

  Future<void> _loadCurrentEmployee() async {
    try {
      final username = html.window.localStorage['remembered_username']?.trim();

      if (username == null || username.isEmpty) {
        throw Exception('No logged-in employee username was found.');
      }

      final employees = await EmployeeAuthService(Supabase.instance.client)
          .getAllEmployees();
      EmployeeAuth? response;
      for (final employee in employees) {
        if (employee.username.trim().toLowerCase() == username.toLowerCase()) {
          response = employee;
          break;
        }
      }
      if (response == null) {
        throw Exception('Employee not found or session expired.');
      }

      final name = response.fullName.trim();
      final id = response.id.trim();

      if (name == null || name.isEmpty || id == null || id.isEmpty) {
        throw Exception('Employee record is missing id or full_name.');
      }

      if (!mounted) return;
      setState(() {
        _currentUserName = name;
        _currentUserId = id;
      });
    } catch (e) {
      print('Error loading current employee: $e');
      if (!mounted) return;
      setState(() {
        _currentUserName = null;
        _currentUserId = null;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _loadCurrentEmployee();
    _loadAuditLogs();
  }

  @override
  void dispose() {
    _processFlowController.dispose();
    super.dispose();
  }

  Future<void> _loadAuditLogs() async {
    setState(() => _isLoading = true);
    try {
      final logs = await _auditService.getOrderAuditLog(widget.order.id);

      DateTime? createdIn;
      try {
        final supabase = Supabase.instance.client;
        var orderRow = await supabase
            .from('sap_main_orders')
            .select('created_in')
            .eq('id', widget.order.id)
            .maybeSingle();

        orderRow ??= await supabase
            .from('sap_done_orders')
            .select('created_in')
            .eq('id', widget.order.id)
            .maybeSingle();

        final createdValue = orderRow?['created_in'];
        if (createdValue != null) {
          createdIn = DateTime.tryParse(createdValue.toString());
        }
      } catch (e) {
        print('Error loading order created_in: $e');
      }

      if (!mounted) return;
      setState(() {
        _auditLogs = logs;
        _createdIn = createdIn;
        _isLoading = false;
      });
    } catch (e) {
      setState(() => _isLoading = false);
    }
  }



  // Convert audit-log labels/legacy names to actual Supabase column names.
  // Some older audit rows store display labels such as "Responsible Engineer"
  // instead of the database column `responsible_engineer`.
  String _databaseFieldName(String fieldName) {
    final normalized = fieldName
        .trim()
        .toLowerCase()
        .replaceAll('_', ' ')
        .replaceAll(RegExp(r'\s+'), ' ');

    switch (normalized) {
      case 'status':
        return 'status';
      case 'responsible engineer':
      case 'resp. engineer':
      case 'resp engineer':
      case 'responsible engineer name':
      case 'engineer':
      case 'engineer name':
        return 'responsible_engineer';
      case 'reviewer':
      case 'reviewer name':
        return 'reviewer';
      case 'correspondence engineer':
      case 'alternative engineer':
      case 'alt. engineer':
      case 'alt engineer':
        return 'correspondence_engineer';
      case 'sales engineer':
      case 'sales engineer name':
        return 'sales_engineer';
      case 'design team':
        return 'design_team';
      case 'factory':
        return 'factory';
      default:
      // Preserve genuine snake_case database columns.
        return fieldName.trim();
    }
  }

  bool _isEngineerField(String? fieldName) {
    if (fieldName == null) return false;
    switch (_databaseFieldName(fieldName)) {
      case 'responsible_engineer':
      case 'reviewer':
      case 'correspondence_engineer':
      case 'sales_engineer':
        return true;
      default:
        return false;
    }
  }

  // Restore a field to its previous value, including null engineer assignments.
  Future<void> _restoreField(Map<String, dynamic> log) async {
    final fieldName = log['field_name']?.toString();
    final databaseFieldName =
    fieldName == null ? null : _databaseFieldName(fieldName);
    final oldValue = log['old_value'];
    final newValue = log['new_value'];

    if (fieldName == null || (oldValue == null && !_isEngineerField(fieldName))) {
      _showSnackBar('Cannot restore this change', isError: true);
      return;
    }

    // Don't restore if it's a delete action
    if (log['action_type'] == 'delete') {
      _showSnackBar('Cannot restore deleted orders', isError: true);
      return;
    }

    if (_currentUserName == null || _currentUserId == null) {
      await _loadCurrentEmployee();
    }

    if (_currentUserName == null || _currentUserId == null) {
      _showSnackBar(
        'Could not identify the logged-in employee.',
        isError: true,
      );
      return;
    }

    setState(() => _isRestoring = true);

    try {
      final supabase = Supabase.instance.client;

      // Find the order in its actual table. Orders can be in either the
      // active table or the done table, so never assume sap_main_orders.
      final mainLookup = await supabase
          .from('sap_main_orders')
          .select('*')
          .eq('id', widget.order.id)
          .maybeSingle();
      final doneLookup = await supabase
          .from('sap_done_orders')
          .select('*')
          .eq('id', widget.order.id)
          .maybeSingle();

      if (mainLookup == null && doneLookup == null) {
        throw Exception('Order was not found in either SAP orders table.');
      }
      if (mainLookup != null && doneLookup != null) {
        throw Exception(
          'Order exists in both SAP tables. Restore cancelled to avoid duplicates.',
        );
      }

      final isCurrentlyInDone = doneLookup != null;
      final currentRow = Map<String, dynamic>.from(
        (isCurrentlyInDone ? doneLookup : mainLookup) as Map,
      );
      final targetRow = Map<String, dynamic>.from(currentRow)
        ..[databaseFieldName!] = oldValue;

      // The Done status belongs in sap_done_orders. Any other restored status
      // belongs in sap_main_orders. Move the full row and remove the old copy.
      final restoredStatus = (targetRow['status'] ?? '').toString().trim();
      final targetIsDone = restoredStatus.toLowerCase() == 'done';

      if (databaseFieldName == 'status' && targetIsDone != isCurrentlyInDone) {
        if (targetIsDone) {
          await supabase
              .from('sap_done_orders')
              .upsert(targetRow, onConflict: 'id');
          await supabase
              .from('sap_main_orders')
              .delete()
              .eq('id', widget.order.id);
        } else {
          await supabase
              .from('sap_main_orders')
              .upsert(targetRow, onConflict: 'id');
          await supabase
              .from('sap_done_orders')
              .delete()
              .eq('id', widget.order.id);
        }
      } else {
        await supabase
            .from(isCurrentlyInDone ? 'sap_done_orders' : 'sap_main_orders')
            .update({databaseFieldName!: oldValue})
            .eq('id', widget.order.id);
      }

      // Log the restoration in audit
      await _auditService.logChange(
        orderId: widget.order.id,
        designOrder: widget.order.designOrder,
        fieldName: databaseFieldName!,
        oldValue: newValue?.toString(),
        newValue: oldValue?.toString(),
        changedBy: _currentUserName!,
        changedById: _currentUserId!,
        actionType: 'restore',
        notes: 'Restored from audit log: ${_formatDateTime(log['changed_at'])}',
      );

      _showSnackBar(
        '✅ Restored ${_formatFieldName(databaseFieldName)} to previous value',
      );

      // Reload audit logs
      await _loadAuditLogs();
    } catch (e) {
      print('Error restoring: $e');
      _showSnackBar('Error restoring: $e', isError: true);
    } finally {
      setState(() => _isRestoring = false);
    }
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: GoogleFonts.cairo()),
        backgroundColor: isError ? Colors.red : Colors.green,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // Process Flow includes normal status changes and restore actions,
  // ordered chronologically so restores appear in the same timeline.
  List<Map<String, dynamic>> get _processFlowEvents {
    final events = _auditLogs.where((log) {
      final isStatusChange =
          log['field_name'] == 'status' && log['action_type'] != 'restore';
      final isRestore = log['action_type'] == 'restore';
      return isStatusChange || isRestore;
    }).toList();

    events.sort((a, b) {
      final aDate = DateTime.tryParse(a['changed_at']?.toString() ?? '') ??
          DateTime(2000);
      final bDate = DateTime.tryParse(b['changed_at']?.toString() ?? '') ??
          DateTime(2000);
      return aDate.compareTo(bDate);
    });
    return events;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _backgroundColor,
      appBar: AppBar(
        title: Text(
          'Order Tracking',
          style: GoogleFonts.cairo(fontWeight: FontWeight.w600),
        ),
        backgroundColor: _isDark ? const Color(0xFF000000) : const Color(0xFF0F172A),
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _loadAuditLogs,
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: _isLoading
          ? Center(
        child: CircularProgressIndicator(
          color: Theme.of(context).colorScheme.primary,
        ),
      )
          : SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeader(),
            const SizedBox(height: 24),
            _buildProcessFlow(),
            const SizedBox(height: 24),
            _buildOrderSummary(),
            const SizedBox(height: 24),
            _buildAuditLogSection(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borderColor),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.receipt_long,
                      color: Color(0xFF6366F1),
                      size: 16,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      widget.order.designOrder,
                      style: GoogleFonts.cairo(
                        fontSize: 24,
                        fontWeight: FontWeight.w700,
                        color: _textColor,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF6366F1).withOpacity(0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        widget.order.status,
                        style: GoogleFonts.cairo(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF6366F1),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  widget.order.description,
                  style: GoogleFonts.cairo(
                    fontSize: 14,
                    color: _secondaryTextColor,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.order.customerName,
                  style: GoogleFonts.cairo(
                    fontSize: 13,
                    color: _tertiaryTextColor,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProcessFlow() {
    final processFlowEvents = _processFlowEvents;

    return Container(
      padding: const EdgeInsets.all(36),
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borderColor),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.route, color: Color(0xFF6366F1), size: 20),
          const SizedBox(width: 8),
          Text('Process Flow', style: GoogleFonts.cairo(fontSize: 18, fontWeight: FontWeight.w600, color: _textColor)),
          const Spacer(),
          if (widget.order.deliveryDate != null)
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text('Delivery Date', style: GoogleFonts.cairo(fontSize: 11, color: _secondaryTextColor)),
              Text(widget.order.deliveryDate!, style: GoogleFonts.cairo(fontSize: 14, fontWeight: FontWeight.w600, color: _textColor)),
            ]),
        ]),
        const SizedBox(height: 24),

        Scrollbar(
          controller: _processFlowController,
          thumbVisibility: true,
          trackVisibility: true,
          interactive: true,
          child: SingleChildScrollView(
            controller: _processFlowController,
            scrollDirection: Axis.horizontal,
            child: Row(
              children: List.generate(
                processFlowEvents.length + 2,
                    (index) {
                  // First step is always the order import/creation date.
                  if (index == 0) {
                    return Row(
                      children: [
                        _buildStepCircle(
                          status: 'Imported',
                          isCompleted: true,
                          isCurrent: false,
                          auditLog: _createdIn == null
                              ? null
                              : {'changed_at': _createdIn!.toIso8601String()},
                        ),
                        _buildConnector(isCompleted: true),
                      ],
                    );
                  }

                  // Final step is the order's current status.
                  if (index == processFlowEvents.length + 1) {
                    return _buildStepCircle(
                      status: widget.order.status,
                      isCompleted: false,
                      isCurrent: true,
                      auditLog: null,
                    );
                  }

                  // Every step after Imported shows the new status value.
                  final audit = processFlowEvents[index - 1];
                  final newValue = audit['new_value']?.toString();
                  final completedStatus =
                  (newValue == null || newValue.trim().isEmpty)
                      ? 'Unknown'
                      : newValue;

                  final isRestore = audit['action_type'] == 'restore';

                  return Row(
                    children: [
                      _buildStepCircle(
                        status: completedStatus,
                        isCompleted: true,
                        isCurrent: false,
                        auditLog: audit,
                        isRestore: isRestore,
                      ),
                      _buildConnector(isCompleted: true),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ]),
    );
  }


  Widget _buildStepCircle({
    required String status,
    required bool isCompleted,
    required bool isCurrent,
    Map<String, dynamic>? auditLog,
    bool isRestore = false,
  })
  {
    Color circleColor;
    Color textColor;
    IconData icon;
    String? dateStr;
    String? changedBy;

    if (isCompleted) {
      circleColor = isRestore ? Colors.purple : const Color(0xFF059669);
      textColor = isRestore ? Colors.purple : const Color(0xFF059669);
      icon = isRestore ? Icons.restore : Icons.check_circle;
      if (auditLog != null) {
        dateStr = _formatDate(auditLog['changed_at']);
        changedBy = auditLog['changed_by'];
      }
    } else if (isCurrent) {
      circleColor = const Color(0xFFD97706);
      textColor = const Color(0xFFD97706);
      icon = Icons.play_circle;
    } else {
      circleColor = const Color(0xFFD97706);
      textColor = const Color(0xFFD97706);
      icon = Icons.schedule;
    }

    return SizedBox(
      width: 150,
      child: Column(
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: circleColor.withOpacity(0.1),
              shape: BoxShape.circle,
              border: Border.all(color: circleColor, width: 2.5),
            ),
            child: Icon(icon, color: circleColor, size: 26),
          ),
          const SizedBox(height: 8),
          Text(
            status.length > 18 ? '${status.substring(0, 16)}...' : status,
            style: GoogleFonts.cairo(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          if (isCompleted && dateStr != null) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: (isRestore ? Colors.purple : const Color(0xFF059669))
                    .withOpacity(0.08),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: (isRestore ? Colors.purple : const Color(0xFF059669))
                      .withOpacity(0.2),
                ),
              ),
              child: Column(
                children: [
                  Text(
                    isRestore ? 'Restored' : 'Completed',
                    style: GoogleFonts.cairo(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: isRestore ? Colors.purple : const Color(0xFF059669),
                    ),
                  ),
                  Text(
                    dateStr,
                    style: GoogleFonts.cairo(
                      fontSize: 9,
                      color: _secondaryTextColor,
                    ),
                  ),
                  if (changedBy != null)
                    Text(
                      changedBy,
                      style: GoogleFonts.cairo(
                        fontSize: 9,
                        color: _secondaryTextColor,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
            ),
          ] else if (isCurrent) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFD97706).withOpacity(0.08),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: const Color(0xFFD97706).withOpacity(0.2),
                ),
              ),
              child: Text(
                'Current',
                style: GoogleFonts.cairo(
                  fontSize: 10,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFFD97706),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildConnector({required bool isCompleted}) {
    return Container(
      width: 50,
      height: 3,
      color: isCompleted ? const Color(0xFF059669) : _borderColor,
      margin: const EdgeInsets.only(bottom: 70),
    );
  }

  Widget _buildOrderSummary() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Order Summary',
            style: GoogleFonts.cairo(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: _textColor,
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              _buildSummaryItem('Customer', widget.order.customerName),
              _buildSummaryItem('Contract', widget.order.contractNumber),
              _buildSummaryItem(
                'QTY',
                '${widget.order.quantity} ${widget.order.unitOfMeasure}',
              ),
              _buildSummaryItem(
                'Value',
                '\$${_formatNumber(widget.order.value)}',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _buildSummaryItem('Sales Engineer', widget.order.salesEngineer),
              _buildSummaryItem('Factory', widget.order.factory ?? 'N/A'),
              _buildSummaryItem(
                'Design Team',
                widget.order.designTeam ?? 'N/A',
              ),
              _buildSummaryItem('Order Date', widget.order.orderDate ?? 'N/A'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAuditLogSection() {
    if (_auditLogs.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _cardColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.history, color: Color(0xFF6366F1), size: 20),
              const SizedBox(width: 8),
              Text(
                'Change History',
                style: GoogleFonts.cairo(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: _textColor,
                ),
              ),
              const Spacer(),
              Text(
                '${_auditLogs.length} changes',
                style: GoogleFonts.cairo(
                  fontSize: 12,
                  color: _secondaryTextColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          ..._auditLogs.map((log) => _buildAuditLogItem(log)),
        ],
      ),
    );
  }

  Widget _buildAuditLogItem(Map<String, dynamic> log) {
    final isDelete = log['action_type'] == 'delete';
    final isRestore = log['action_type'] == 'restore';
    final isStatus = log['field_name'] == 'status';

    IconData icon = isDelete
        ? Icons.delete
        : isRestore
        ? Icons.restore
        : (isStatus ? Icons.swap_horiz : Icons.edit);

    Color color = isDelete
        ? Colors.red
        : isRestore
        ? Colors.purple
        : (isStatus ? const Color(0xFF6366F1) : Colors.blue);

    // Check if this log can be restored (not a delete or restore action)
    final canRestore =
        !isDelete &&
            !isRestore &&
            (log['old_value'] != null || _isEngineerField(log['field_name']?.toString()));

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          border: Border.all(color: _borderColor.withOpacity(0.5)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: color.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(icon, size: 16, color: color),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RichText(
                    text: TextSpan(
                      style: GoogleFonts.cairo(
                        fontSize: 13,
                        color: _textColor,
                      ),
                      children: [
                        TextSpan(
                          text: _formatFieldName(log['field_name']),
                          style: GoogleFonts.cairo(fontWeight: FontWeight.w600),
                        ),
                        if (isRestore) ...[
                          TextSpan(
                            text: ' (Restored)',
                            style: GoogleFonts.cairo(
                              color: Colors.purple,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const TextSpan(text: ': '),
                        if (log['old_value'] != null)
                          TextSpan(
                            text: '${log['old_value']}',
                            style: GoogleFonts.cairo(
                              color: _isDark ? Colors.red.shade300 : Colors.red.shade700,
                              decoration: isRestore ? null : TextDecoration.lineThrough,
                            ),
                          ),
                        if (log['old_value'] != null && log['new_value'] != null)
                          const TextSpan(text: ' → '),
                        if (log['new_value'] != null)
                          TextSpan(
                            text: '${log['new_value']}',
                            style: GoogleFonts.cairo(
                              color: const Color(0xFF059669),
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'By ${log['changed_by']} • ${_formatDateTime(log['changed_at'])}',
                    style: GoogleFonts.cairo(
                      fontSize: 11,
                      color: _secondaryTextColor,
                    ),
                  ),
                  if (log['notes'] != null && log['notes'].toString().isNotEmpty)
                    Text(
                      log['notes'].toString(),
                      style: GoogleFonts.cairo(
                        fontSize: 10,
                        color: _secondaryTextColor,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                ],
              ),
            ),
            if (canRestore)
              TextButton.icon(
                onPressed: _isRestoring ? null : () => _restoreField(log),
                icon: const Icon(Icons.restore, size: 16),
                label: Text(
                  'Restore',
                  style: GoogleFonts.cairo(fontSize: 11),
                ),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.purple,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSummaryItem(String label, String value) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: GoogleFonts.cairo(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: _secondaryTextColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: GoogleFonts.cairo(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: _textColor,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  String _formatFieldName(String? field) {
    switch (field) {
      case 'status':
        return 'Status';
      case 'design_team':
        return 'Design Team';
      case 'responsible_engineer':
        return 'Resp. Engineer';
      case 'reviewer':
        return 'Reviewer';
      case 'correspondence_engineer':
        return 'Alt. Engineer';
      case 'sales_engineer':
        return 'Sales Engineer';
      case 'factory':
        return 'Factory';
      case 'order_deleted':
        return 'Order Deleted';
      default:
        return field ?? 'Unknown';
    }
  }

  String _formatDate(String? dateTimeStr) {
    if (dateTimeStr == null) return '';
    try {
      return DateFormat('MMM dd, yyyy').format(DateTime.parse(dateTimeStr));
    } catch (e) {
      return '';
    }
  }

  String _formatDateTime(String? dateTimeStr) {
    if (dateTimeStr == null) return '';
    try {
      return DateFormat('MMM dd, HH:mm').format(DateTime.parse(dateTimeStr));
    } catch (e) {
      return dateTimeStr;
    }
  }

  String _formatNumber(double number) {
    if (number == 0) return '0.00';
    final parts = number.toStringAsFixed(2).split('.');
    final buffer = StringBuffer();
    for (int i = 0; i < parts[0].length; i++) {
      if (i > 0 && (parts[0].length - i) % 3 == 0) buffer.write(',');
      buffer.write(parts[0][i]);
    }
    return '${buffer.toString()}.${parts[1]}';
  }
}

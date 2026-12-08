from __future__ import annotations

from PyQt5.QtCore import Qt
from PyQt5.QtWidgets import (
    QApplication,
    QCheckBox,
    QGroupBox,
    QHBoxLayout,
    QLabel,
    QPlainTextEdit,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from .controller import AppEssentialsController


class UpdatesDiagnosticsWidget(QWidget):
    """Standardized 3-section Settings panel: Version & Updates, Debug Information, Application Logs."""

    def __init__(self, controller: AppEssentialsController, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.controller = controller
        root = QVBoxLayout(self)
        root.setSpacing(12)

        # Band 1: Version & Updates
        g_upd = QGroupBox("Version & Updates")
        l_upd = QVBoxLayout(g_upd)
        self.version_label = QLabel()
        self.status_label = QLabel()
        self.status_label.setWordWrap(True)
        row_upd = QHBoxLayout()
        self.check_btn = QPushButton("Check for updates")
        self.check_btn.clicked.connect(self._on_check)
        self.install_btn = QPushButton("Install update & restart")
        self.install_btn.clicked.connect(self._on_install)
        row_upd.addWidget(self.check_btn)
        row_upd.addWidget(self.install_btn)
        row_upd.addStretch(1)
        self.auto_check_cb = QCheckBox("Check automatically on startup")
        self.auto_check_cb.toggled.connect(self._on_auto_check)
        l_upd.addWidget(self.version_label)
        l_upd.addWidget(self.status_label)
        l_upd.addLayout(row_upd)
        l_upd.addWidget(self.auto_check_cb)
        root.addWidget(g_upd)

        # Band 2: Debug Information
        g_dbg = QGroupBox("Debug Information")
        l_dbg = QVBoxLayout(g_dbg)
        self.debug_preview = QPlainTextEdit()
        self.debug_preview.setReadOnly(True)
        self.debug_preview.setMaximumHeight(150)
        row_dbg = QHBoxLayout()
        self.copy_btn = QPushButton("Copy debug info")
        self.copy_btn.clicked.connect(self._on_copy)
        self.export_btn = QPushButton("Export debug dump…")
        self.export_btn.clicked.connect(self._on_export)
        self.feedback_label = QLabel()
        row_dbg.addWidget(self.copy_btn)
        row_dbg.addWidget(self.export_btn)
        row_dbg.addWidget(self.feedback_label, 1)
        l_dbg.addWidget(self.debug_preview)
        l_dbg.addLayout(row_dbg)
        root.addWidget(g_dbg)

        # Band 3: Application Logs
        g_log = QGroupBox("Application Logs")
        l_log = QVBoxLayout(g_log)
        self.log_path_label = QLabel()
        self.log_path_label.setTextInteractionFlags(Qt.TextSelectableByMouse)
        self.log_path_label.setWordWrap(True)
        row_log = QHBoxLayout()
        self.open_log_btn = QPushButton("Open log file")
        self.open_log_btn.clicked.connect(lambda: self.controller.open_log_file())
        self.open_dir_btn = QPushButton("Open logs folder")
        self.open_dir_btn.clicked.connect(lambda: self.controller.open_logs_folder())
        row_log.addWidget(self.open_log_btn)
        row_log.addWidget(self.open_dir_btn)
        row_log.addStretch(1)
        self.verbose_cb = QCheckBox("Debug logging (verbose)")
        self.verbose_cb.toggled.connect(self._on_verbose)
        l_log.addWidget(self.log_path_label)
        l_log.addLayout(row_log)
        l_log.addWidget(self.verbose_cb)
        root.addWidget(g_log)
        root.addStretch(1)

        self.refresh()

    def refresh(self) -> None:
        snap = self.controller.snapshot()
        self.version_label.setText(
            f"v{snap.current_version}  |  build {snap.build_id}  |  channel: {snap.install_channel}"
        )
        self.status_label.setText(snap.status_message)
        self.install_btn.setVisible(snap.can_apply)
        self.auto_check_cb.blockSignals(True)
        self.auto_check_cb.setChecked(snap.auto_check_enabled)
        self.auto_check_cb.blockSignals(False)
        self.verbose_cb.blockSignals(True)
        self.verbose_cb.setChecked(snap.verbose_logging)
        self.verbose_cb.blockSignals(False)
        self.debug_preview.setPlainText(snap.debug_report_markdown)
        self.log_path_label.setText(f"Log file: {snap.log_file_path}\nLogs folder: {snap.logs_dir}")

    def _on_check(self) -> None:
        self.controller.check_for_updates()
        self.refresh()

    def _on_install(self) -> None:
        self.controller.install_update()
        self.refresh()

    def _on_auto_check(self, checked: bool) -> None:
        self.controller.set_auto_check(checked)
        self.refresh()

    def _on_verbose(self, checked: bool) -> None:
        self.controller.set_verbose_logging(checked)
        self.refresh()

    def _on_copy(self) -> None:
        snap = self.controller.snapshot()
        cb = QApplication.clipboard()
        if cb is not None:
            cb.setText(snap.debug_report_markdown)
        self.feedback_label.setText("Copied debug info to clipboard.")

    def _on_export(self) -> None:
        path = self.controller.export_debug_dump()
        self.feedback_label.setText(f"Exported: {path}")

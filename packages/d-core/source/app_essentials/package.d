/// Reusable Software Product Essentials for D applications (auto-update, diagnostics, logging, handoff).
module app_essentials;

public import app_essentials.redaction;
public import app_essentials.versioning;
public import app_essentials.logging;
public import app_essentials.http;
public import app_essentials.diagnostics;
public import app_essentials.updater;
public import app_essentials.handoff;
public import app_essentials.manager;

/// Canonical library version stamped in root VERSION.
enum string appEssentialsVersion = {
    import std.string : strip;
    return import("VERSION").strip;
}();

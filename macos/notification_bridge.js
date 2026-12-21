ObjC.import("Foundation");
ObjC.import("AppKit");

function plain(value) {
    return typeof value === "string" ? value.slice(0, 600) : "";
}

function decodeHex(hex) {
    const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let base64 = "";
    for (let i = 0; i < hex.length; i += 6) {
        const chunk = hex.slice(i, i + 6);
        const value = parseInt(chunk.padEnd(6, "0"), 16);
        base64 += alphabet[(value >> 18) & 63] + alphabet[(value >> 12) & 63]
            + (chunk.length >= 4 ? alphabet[(value >> 6) & 63] : "=")
            + (chunk.length >= 6 ? alphabet[value & 63] : "=");
    }
    return $.NSData.alloc.initWithBase64EncodedStringOptions(base64, 0);
}

function exportRows(rows) {
    return rows.flatMap(row => {
        if (typeof row.bundle !== "string" || !row.uuid || typeof row.payload !== "string" ||
            !Number.isFinite(row.delivered)) return [];
        try {
            const data = decodeHex(row.payload);
            const plist = ObjC.deepUnwrap($.NSPropertyListSerialization
                .propertyListWithDataOptionsFormatError(data, 0, null, null));
            const request = plist.req || {};
            const title = plain(request.titl);
            const body = [plain(request.subt), plain(request.body)].filter(Boolean).join("\n").slice(0, 600);
            if (!title && !body) return [];
            let app = row.bundle;
            const url = $.NSWorkspace.sharedWorkspace.URLForApplicationWithBundleIdentifier(row.bundle);
            if (url && !url.isNil()) {
                const name = $.NSFileManager.defaultManager.displayNameAtPath(url.path);
                if (name && !name.isNil()) app = ObjC.unwrap(name).replace(/\.app$/, "");
            }
            return [{id: row.uuid, bundle: row.bundle, app, title,
                body, delivered: Math.round((row.delivered + 978307200) * 1000)}];
        } catch (_) {
            return [];
        }
    });
}

function readGuestNotifications() {
    const home = ObjC.unwrap($.NSHomeDirectory());
    const database = home + "/Library/Group Containers/group.com.apple.usernoted/db2/db";
    const since = Math.floor(Date.now() / 1000) - 978307200 - 86400;
    const query = "SELECT hex(record.uuid) AS uuid, app.identifier AS bundle, " +
        "record.delivered_date AS delivered, hex(record.data) AS payload " +
        "FROM record JOIN app ON app.app_id = record.app_id " +
        "WHERE record.delivered_date >= " + since + " AND length(record.data) <= 65536 " +
        "ORDER BY record.rec_id DESC LIMIT 32";
    const pipe = $.NSPipe.pipe;
    const task = $.NSTask.alloc.init;
    task.launchPath = "/usr/bin/sqlite3";
    task.arguments = ["-readonly", "-json", database, query];
    task.standardOutput = pipe;
    task.standardError = $.NSFileHandle.fileHandleWithNullDevice;
    task.launch;
    const output = pipe.fileHandleForReading.readDataToEndOfFile;
    task.waitUntilExit;
    if (task.terminationStatus !== 0) return {state: "unavailable", items: []};
    const json = output.length ? ObjC.unwrap($.NSString.alloc.initWithDataEncoding(output, $.NSUTF8StringEncoding)) : "[]";
    return {state: "ready", items: exportRows(JSON.parse(json))};
}

function updateSnapshot() {
    const folder = ObjC.unwrap($.NSHomeDirectory()) + "/Library/Caches/WSM/notifications";
    const manager = $.NSFileManager.defaultManager;
    manager.createDirectoryAtPathWithIntermediateDirectoriesAttributesError(folder, true,
        {NSFilePosixPermissions: 448}, null);
    let snapshot;
    try {
        snapshot = readGuestNotifications();
    } catch (_) {
        snapshot = {state: "unavailable", items: []};
    }
    snapshot.updated = Date.now();
    const path = folder + "/snapshot.json";
    if ($(JSON.stringify(snapshot)).writeToFileAtomicallyEncodingError(path, true, $.NSUTF8StringEncoding, null))
        manager.setAttributesOfItemAtPathError({NSFilePosixPermissions: 384}, path, null);
}

function run() { updateSnapshot(); }
function idle() { updateSnapshot(); return 3; }

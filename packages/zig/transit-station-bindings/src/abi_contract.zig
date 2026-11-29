const std = @import("std");
const abi = @import("station_abi");
const s = @import("transit_station");
fn cType(comptime T: type) []const u8 {
    if (T == void) return "void";
    if (T == u32 or T == abi.Status) return "uint32_t";
    if (T == u64) return "uint64_t";
    if (T == usize) return "size_t";
    if (T == [*]const u8 or T == *const [32]u8) return "const uint8_t *";
    if (T == *abi.growing.Server or T == ?*abi.growing.Server) return "station_growing_server *";
    if (T == *?*abi.growing.Server) return "station_growing_server **";
    if (T == *abi.query_client.Client or T == ?*abi.query_client.Client) return "station_query_client *";
    if (T == *?*abi.query_client.Client) return "station_query_client **";
    if (T == *abi.catalog_client.Client or T == ?*abi.catalog_client.Client) return "station_catalog_client *";
    if (T == *?*abi.catalog_client.Client) return "station_catalog_client **";
    if (T == *const abi.Buffer) return "const station_buffer *";
    if (T == ?*abi.Buffer) return "station_buffer *";
    if (T == *?*abi.Buffer) return "station_buffer **";
    @compileError("Unsupported Station ABI type: " ++ @typeName(T));
}
pub fn main(init: std.process.Init) !void {
    var bytes: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writerStreaming(init.io, &bytes);
    var out: std.json.Stringify = .{ .writer = &writer.interface, .options = .{ .whitespace = .indent_2 } };
    try out.beginObject();
    try s.protocol.Schema.field(&out, "version", abi.version);
    try s.protocol.Schema.field(&out, "definition", s.protocol.Growth.current_definition);
    try s.protocol.Schema.field(&out, "minimum_stack_bytes", abi.minimum_stack_bytes);
    try s.protocol.Schema.field(&out, "limits", .{ .handler_action_bytes = s.protocol.max_body, .handler_table_result_bytes = (abi.growing.Capabilities{}).table_result_bytes, .catalog_line_bytes = abi.host.catalog_line_bytes, .catalog_action_bytes = abi.catalog_client.bridge.max_input_bytes, .catalog_intent_bytes = abi.catalog_client.max_intent_bytes, .query_bundle_bytes = abi.query_client.bridge.q.Bundle.max_bytes });
    try out.objectField("statuses");
    try out.beginObject();
    inline for (@typeInfo(abi.Status).@"enum".field_names, @typeInfo(abi.Status).@"enum".field_values) |name, value| try s.protocol.Schema.field(&out, name, value);
    try out.endObject();
    try out.objectField("functions");
    try out.beginArray();
    inline for (@typeInfo(abi.Api).@"struct".decl_names) |name| {
        const function = @typeInfo(@TypeOf(@field(abi.Api, name))).@"fn";
        try out.beginObject();
        try s.protocol.Schema.field(&out, "name", name);
        try s.protocol.Schema.field(&out, "result", cType(function.return_type.?));
        try out.objectField("parameters");
        try out.beginArray();
        inline for (function.param_types) |T| try out.write(cType(T.?));
        try out.endArray();
        try out.endObject();
    }
    try out.endArray();
    try out.objectField("schemas");
    try out.beginObject();
    inline for (.{ "ArrowCell", "HostConfig", "HostRequest", "GrowingConfig", "GrowingAction", "GrowingResult", "GrowingEvent", "GrowingCapabilities", "HttpCodecAction", "HttpCodecResult", "HttpReadAction", "HttpReadResult", "GrpcCodecAction", "GrpcCodecResult", "GrpcReadAction", "GrpcReadResult", "DocumentCodecAction", "DocumentCodecResult", "DocumentReadAction", "DocumentReadResult", "UnifiedQueryCodecAction", "UnifiedQueryCodecResult", "LogicalCodecAction", "LogicalCodecResult", "UnifiedQueryConfig", "UnifiedQueryAction", "UnifiedQueryResult", "CatalogConfig", "CatalogAction", "CatalogResult", "BehaviorAction", "BehaviorResult" }, .{ abi.actions.ArrowCell, abi.host.Config, abi.host.Request, abi.growing.Config, abi.growing.actions.Action, abi.growing.actions.Result, abi.growing.Event, abi.growing.Capabilities, abi.http.Action, abi.http.Result, abi.http.ReadAction, abi.http.ReadResult, abi.grpc.Action, abi.grpc.Result, abi.grpc.ReadAction, abi.grpc.ReadResult, abi.document.Action, abi.document.Result, abi.document_bridge.ReadAction, abi.document_bridge.ReadResult, abi.unified_query.Action, abi.unified_query.Result, abi.logical_codec.Action, abi.logical_codec.Result, abi.query_client.Config, abi.query_client.bridge.Action, abi.query_client.bridge.Result, abi.catalog_client.Config, abi.catalog_client.bridge.Action, abi.catalog_client.bridge.Result, abi.catalog_client.Behavior.Action, abi.catalog_client.Behavior.Result }) |name, T| {
        try out.objectField(name);
        // Foreign text includes whole frozen requests and IPC encoded as hex.
        // It is not the kernel's 256-byte opaque Value. Domain helpers impose
        // their narrower field budgets, and the host bounds the complete line.
        const behavior_value = T == abi.catalog_client.Behavior.Action or T == abi.catalog_client.Behavior.Result;
        const recursive = behavior_value or T == abi.actions.ArrowCell or T == abi.growing.actions.Action or T == abi.growing.actions.Result or T == abi.host.Config or T == abi.host.Request or T == abi.unified_query.Action or T == abi.unified_query.Result or T == abi.query_client.bridge.Action or T == abi.query_client.bridge.Result or T == abi.catalog_client.bridge.Action or T == abi.catalog_client.bridge.Result;
        const catalog_value = T == abi.catalog_client.bridge.Action or T == abi.catalog_client.bridge.Result;
        const query_value = T == abi.query_client.bridge.Action or T == abi.query_client.bridge.Result;
        const options: s.protocol.Schema.Options = .{ .safe_integers = true, .text_max_length = if (behavior_value) abi.catalog_client.Behavior.max_bytes else if (catalog_value) abi.catalog_client.bridge.max_input_bytes else if (query_value) abi.query_client.bridge.q.fuze.Sql.max_statement_bytes else s.protocol.max_body * 2, .sequence_max_length = if (catalog_value) 65536 else abi.http.http.Request.maximum_pieces, .output = T == abi.catalog_client.Behavior.Result or T == abi.actions.ArrowCell or T == abi.growing.Event or T == abi.growing.actions.Result or T == abi.growing.Capabilities or T == abi.http.Result or T == abi.http.ReadResult or T == abi.grpc.Result or T == abi.grpc.ReadResult or T == abi.document.Result or T == abi.document_bridge.ReadResult or T == abi.unified_query.Result or T == abi.logical_codec.Result or T == abi.query_client.bridge.Result or T == abi.catalog_client.bridge.Result };
        if (recursive) try s.protocol.Schema.writeRecursive(T, &out, options) else try s.protocol.Schema.write(T, &out, options);
    }
    try out.endObject();
    try out.endObject();
    try writer.interface.writeByte('\n');
    try writer.interface.flush();
}

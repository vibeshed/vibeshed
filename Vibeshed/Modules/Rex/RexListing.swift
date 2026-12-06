import Foundation

/// Lists every session, tab and pane on a Rex server in one `rex do` call (~40 ms for
/// a handful of panes): a Lua script walks them on the server instead of the CLI
/// running once per pane. Lua scripts need no Remote Control, unlike app actions.
enum RexListing {
    /// Returns `{sessions = {{id, label, active, tabs = {{id, label, index, focused,
    /// panes = {{id, title, directory, process, pid, root_pid, status, floating}}}}}}}`.
    /// A connection sees a session's layout only once attached to it, which is
    /// what the CLI does for its own commands. A pane whose method fails just lacks
    /// that field.
    static let script = """
    local function call(method, args)
      local ok, result = pcall(rex.call, method, args)
      if ok then return result end
      return nil
    end
    local function method(session_id, block_id, name)
      return call("block.method", {session_id = session_id, block_id = block_id, method = name, args = {}})
    end
    local function pane(session_id, block, layer)
      local p = {id = block.block_id, floating = layer.kind ~= "tiled"}
      local title = method(session_id, block.block_id, "title")
      if title then p.title = title.title end
      local process = method(session_id, block.block_id, "process")
      if process then
        if process.foreground then
          p.process = process.foreground.name
          p.pid = process.foreground.pid
          p.directory = process.foreground.cwd
        end
        if process.child then p.root_pid = process.child.pid end
      end
      local pwd = method(session_id, block.block_id, "pwd")
      if pwd and pwd.pwd and pwd.pwd ~= "" then p.directory = pwd.pwd end
      local status = method(session_id, block.block_id, "program_status")
      if status then p.status = status.records end
      return p
    end
    local sessions = {}
    local list = call("session.list") or {}
    for _, s in ipairs(list.sessions or {}) do
      local attached = call("session.attach", {session_id = s.session_id})
      local view = attached and attached.view
      if view then
        local tabs = {}
        for index, w in ipairs(view.windows or {}) do
          local panes = {}
          for _, layer in ipairs(w.layers or {}) do
            for _, block in ipairs(layer.blocks or {}) do
              table.insert(panes, pane(s.session_id, block, layer))
            end
          end
          table.insert(tabs, {id = w.window_id, label = w.label, index = index, focused = w.focused_block_id,
            panes = panes})
        end
        table.insert(sessions, {id = s.session_id, label = s.label, active = view.active_window_id, tabs = tabs})
      end
    end
    return {sessions = sessions}
    """

    static func sessions(cli: RexCLI, server: String? = nil) async throws -> [RexSession] {
        try await RexParser.sessions(cli.script(script, server: server))
    }
}

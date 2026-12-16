keneanung = keneanung or {}
keneanung.queue = keneanung.queue or {}

local function install()
  if not (QeM and QeM.Queue) then return end
  -- Preserve installed queue state when the script is recompiled.
  if keneanung and keneanung.queue and keneanung.queue.qemistryAdapter
    and keneanung.queue.qemistryAdapter.cancelOwner then return end

  keneanung.queue.qemistryAdapter = keneanung.queue.qemistryAdapter or {
    queues = {},
    active = {},
    debug = true,
  }

  local adapter = keneanung.queue.qemistryAdapter
  adapter.nativePrependInstalled = true
  adapter.prepended = adapter.prepended or {}
  adapter.prependClears = adapter.prependClears or {}
  adapter.external = adapter.external or {}
  adapter.clearRequests = adapter.clearRequests or {}

  local function findCommand(entries, command)
    for i, entry in ipairs(entries or {}) do
      if entry.normalised == adapter.normaliseCommand(command) then return i end
    end
  end

  function adapter.normaliseCommand(command)
    command = tostring(command or "")
    command = command:gsub("^%s+", ""):gsub("%s+$", "")
    command = command:gsub("%s+", " ")
    return command:lower()
  end

  function adapter.log(colour, message)
    if not adapter.debug or colour == "grey" or colour == "green" then
      return
    end

    cecho(string.format("<%s>[qemistry-adapter] %s\n", colour or "grey", message))
  end

  function adapter.queueName(serverQueue)
    return "keneanung_" .. tostring(serverQueue):lower()
  end

  function adapter.makeAdderName(serverQueue)
    return "add" .. serverQueue:sub(1, 1):upper() .. serverQueue:sub(2)
  end

  function adapter.ensureQueue(serverQueue)
    serverQueue = tostring(serverQueue):lower()

    if adapter.queues[serverQueue] then
      return adapter.queues[serverQueue]
    end

    local queue = QeM.Queue:new(
      function()
        return adapter.active[serverQueue] == nil
      end,
      { "strict_order", "single_step" }
    )

    -- QeM.Queue:new shallow-copies its prototype, including its queue table.
    queue.queue = {}
    adapter.queues[serverQueue] = queue
    adapter.active[serverQueue] = nil

    local adderName = adapter.makeAdderName(serverQueue)

    if adapter[adderName] == nil then
      adapter[adderName] = function(command)
        return adapter.add(serverQueue, command)
      end
    end

    adapter.log("grey", string.format(
      "created queue: %s, helper: adapter.%s(command)",
      serverQueue,
      adderName
    ))

    return queue
  end

  -- Achaea's queue names describe readiness. Only balance resources can be
  -- spent by an action. Position and affliction gates do not reserve a balance.
  local balanceRequirements = {
    eq = "e", bal = "b", balance = "b", eb = "eb", eqbal = "eb",
    free = "eb", freestand = "eb", full = "ebc",
    class = "c", ship = "s", para = "", unbound = "", stun = "",
  }

  local function requiredBalances(queue)
    local requirements = balanceRequirements[queue]
    if requirements then return requirements end
    if queue:gsub("!?[ebcspwut]", "") ~= "" then return "ebcs" end
    return (queue:gsub("![ebcs]", ""):gsub("[^ebcs]", ""))
  end

  function adapter.canAdmit(serverQueue, consumesBalance)
    local required = requiredBalances(serverQueue)
    local function conflicts(queue, consumes)
      if queue == serverQueue or (consumesBalance == false and consumes == false) then return false end
      local other = requiredBalances(queue)
      for balance in required:gmatch(".") do
        if other:find(balance, 1, true) then return true end
      end
      return false
    end

    for queue, entry in pairs(adapter.active) do
      if conflicts(queue, entry.consumesBalance) then return false end
    end
    for queue, entries in pairs(adapter.external) do
      for _, entry in ipairs(entries) do
        if conflicts(queue, entry.consumesBalance) then return false end
      end
    end
    -- An in-flight clear can still have a server-side command until acknowledged.
    for queue, requests in pairs(adapter.clearRequests) do
      for _, request in ipairs(requests) do
        if not request.ran and request.active and conflicts(queue, request.active.consumesBalance) then return false end
      end
    end
    return true
  end

  function adapter.enqueue(serverQueue, action, consumesBalance, owner)
    local queue = adapter.ensureQueue(serverQueue)
    queue:add(action)
    local entry = queue.queue[#queue.queue]
    entry.consumesBalance = consumesBalance
    entry.owner = owner
  end

  function adapter.doQueue(serverQueue)
    serverQueue = tostring(serverQueue):lower()

    local queue = adapter.queues[serverQueue]
    -- A clear acknowledgment is a barrier: nothing else enters this server queue.
    if not queue or adapter.active[serverQueue] ~= nil
      or #(adapter.clearRequests[serverQueue] or {}) > 0
      or #(adapter.external[serverQueue] or {}) > 0 then return end

    local priority = adapter.prepended[serverQueue]
    while priority and #priority > 0 do
      local entry = priority[1]
      if not entry.valid or entry.valid() then
        if not adapter.canAdmit(serverQueue, entry.consumesBalance) then return end
        table.remove(priority, 1)
        adapter.submit(serverQueue, entry.command, true, entry.valid)
        return
      end
      table.remove(priority, 1)
    end
    local nextAction = queue.queue[1]
    if not nextAction or not adapter.canAdmit(serverQueue, nextAction.consumesBalance) then return end

    local ok, err = pcall(function()
      queue:act()
    end)

    if not ok then
      local message = tostring(err or "")

      if message:find("There are no actions in this queue", 1, true) then
        return
      end

      adapter.log("red", string.format(
        "error while acting %s queue: %s",
        serverQueue,
        message
      ))
    end
  end

  function adapter.pulse(serverQueue)
    if serverQueue then
      adapter.doQueue(serverQueue)
      return
    end

    for name, _ in pairs(adapter.queues) do
      adapter.doQueue(name)
    end
  end

  adapter.preservesSubmissionGuards = true
  adapter.advancesSkippedGuards = true
  function adapter.submit(serverQueue, command, priority, valid, consumesBalance, owner)
    serverQueue = tostring(serverQueue):lower()
    if valid and not valid() then return false end
    if not adapter.canAdmit(serverQueue, consumesBalance) then return false end

    if adapter.active[serverQueue] ~= nil then
      adapter.log("orange", string.format(
        "not submitting %s; active command exists: %s",
        serverQueue,
        adapter.active[serverQueue].command
      ))
      return
    end

    adapter.active[serverQueue] = {
      command = command,
      normalised = adapter.normaliseCommand(command),
      submittedAt = getEpoch(),
      priority = priority,
      valid = valid,
      consumesBalance = consumesBalance,
      owner = owner,
    }

    adapter.log("grey", string.format(
      "submitting to Achaea %s queue: %s",
      serverQueue,
      command
    ))

    send(string.format("queue %s %s %s", priority and "prepend" or "add", serverQueue, command), false)
  end

  function adapter.add(serverQueue, command, consumesBalance, owner)
    serverQueue = tostring(serverQueue):lower()

    if not owner and consumesBalance ~= false and adapter.appendBatchTail
      and adapter.appendBatchTail(serverQueue, command) then return end

    adapter.enqueue(serverQueue, function()
      adapter.submit(serverQueue, command, false, nil, consumesBalance, owner)
    end, consumesBalance, owner)

    adapter.log("grey", string.format(
      "added to local %s backlog: %s",
      serverQueue,
      command
    ))

    adapter.pulse(serverQueue)
  end

  function adapter.addEb(command)
    adapter.add("eb", command)
  end

  -- Keep priority work local. Achaea drains a queue on a single readiness event.
  function adapter.prepend(serverQueue, command, valid)
    serverQueue = tostring(serverQueue):lower()
    if valid and not valid() then return false end
    adapter.ensureQueue(serverQueue)
    local active = adapter.active[serverQueue]
    if findCommand(adapter.prepended[serverQueue], command)
      or (active and active.normalised == adapter.normaliseCommand(command)) then return false end
    adapter.prepended[serverQueue] = adapter.prepended[serverQueue] or {}
    table.insert(adapter.prepended[serverQueue], 1, {
      command = command, normalised = adapter.normaliseCommand(command), valid = valid,
    })
    if active and not adapter.prependClears[serverQueue] then
      adapter.prependClears[serverQueue] = {active = active}
      adapter.trackClear(serverQueue, adapter.prependClears[serverQueue])
      send(string.format('queue clear %s', serverQueue), false)
    end
    adapter.pulse(serverQueue)
    return true
  end

  function adapter.trackClear(serverQueue, request)
    adapter.clearRequests[serverQueue] = adapter.clearRequests[serverQueue] or {}
    table.insert(adapter.clearRequests[serverQueue], request)
  end

  -- Cancel an owner's backlog across all lanes. Only clear a server lane when
  -- that owner still has an action there. Wait for the clear before replaying
  -- unrelated commands that did not already run.
  function adapter.cancelOwner(owner)
    assert(type(owner) == "string" and owner ~= "", "Queue owner required")
    for serverQueue, queue in pairs(adapter.queues) do
      for i = #queue.queue, 1, -1 do
        if queue.queue[i].owner == owner then table.remove(queue.queue, i) end
      end
      local active = adapter.active[serverQueue]
      if active and active.owner == owner then
        local clearing = adapter.prependClears[serverQueue]
        if clearing and clearing.active == active then
          clearing.ownerCancellation = true
        else
          local requests = adapter.clearRequests[serverQueue] or {}
          local pending = requests[#requests]
          if not (pending and pending.ownerCancellation and pending.active == active) then
            adapter.trackClear(serverQueue, {ownerCancellation = true, active = active})
            send("queue clear " .. serverQueue, false)
          end
        end
      end
    end
  end

  function adapter.onCleared(serverQueue)
    serverQueue = tostring(serverQueue):lower()
    local external = adapter.external[serverQueue]
    adapter.external[serverQueue] = nil
    local requests = adapter.clearRequests[serverQueue]
    local clearing = requests and table.remove(requests, 1)
    if not clearing then
      adapter.pulse()
      return
    end
    if clearing.ownerCancellation then
      if adapter.active[serverQueue] == clearing.active then adapter.active[serverQueue] = nil end
      if adapter.prependClears[serverQueue] == clearing then adapter.prependClears[serverQueue] = nil end
      local backlog = adapter.ensureQueue(serverQueue).queue
      for i = #(external or {}), 1, -1 do
        local entry = external[i]
        table.insert(backlog, 1, {consumesBalance = entry.consumesBalance, code = function()
          adapter.submit(serverQueue, entry.command, false, nil, entry.consumesBalance)
        end})
      end
      adapter.pulse()
      return
    end
    adapter.prependClears[serverQueue] = nil
    local displaced = clearing.active
    if adapter.active[serverQueue] == displaced then adapter.active[serverQueue] = nil end
    if not clearing.cancelled and not clearing.ran then
      if displaced.priority then
        -- New prepends precede the displaced priority action.
        table.insert(adapter.prepended[serverQueue], displaced)
      else
        table.insert(adapter.queues[serverQueue].queue, 1, {owner = displaced.owner, consumesBalance = displaced.consumesBalance, code = function()
          if not displaced.valid or displaced.valid() then
            adapter.submit(serverQueue, displaced.command, false, displaced.valid, displaced.consumesBalance, displaced.owner)
          elseif type(tempTimer) == "function" then
            tempTimer(0, function() adapter.pulse(serverQueue) end)
          end
        end})
      end
    end
    adapter.pulse()
  end

  function adapter.onPrepended(command, serverQueue)
    serverQueue = tostring(serverQueue):lower()
    local active = adapter.active[serverQueue]
    if active and active.normalised == adapter.normaliseCommand(command) then
      return adapter.onAdded(command, serverQueue)
    end
    -- Raw QUEUE commands are observed, but remain server-managed.
    adapter.external[serverQueue] = adapter.external[serverQueue] or {}
    table.insert(adapter.external[serverQueue], 1, {
      command = command, normalised = adapter.normaliseCommand(command),
    })
  end

  function adapter.addEq(command)
    adapter.add("eq", command)
  end

  function adapter.addBal(command)
    adapter.add("bal", command)
  end

  function adapter.onAdded(command, serverQueue)
    serverQueue = tostring(serverQueue):lower()
    if findCommand(adapter.prepended[serverQueue], command) then return end

    local active = adapter.active[serverQueue]
    local actual = adapter.normaliseCommand(command)

    if not active or active.normalised ~= actual then
      adapter.external[serverQueue] = adapter.external[serverQueue] or {}
      table.insert(adapter.external[serverQueue], {
        command = command, normalised = actual,
      })
      return
    end

    adapter.log("green", string.format(
      "Achaea accepted %s command: %s",
      serverQueue,
      command
    ))
  end

  function adapter.onRunning(serverQueue, command)
    serverQueue = tostring(serverQueue):lower()
    local actual = adapter.normaliseCommand(command)
    local function matchesQueue(queue)
      local active = adapter.active[queue]
      return (active and active.normalised == actual)
        or findCommand(adapter.external[queue], command)
    end

    -- The execution banner can name a different queue than the acceptance banner.
    -- Prefer an exact queue match, then require a unique owner across queues.
    if not matchesQueue(serverQueue) then
      local owner
      for _, tracked in ipairs({adapter.queues, adapter.external}) do
        for queue in pairs(tracked) do
          if queue ~= owner and matchesQueue(queue) then
            if owner then
              adapter.log("orange", string.format(
                "Achaea ran %s command with ambiguous queue ownership: %s", serverQueue, command
              ))
              return
            end
            owner = queue
          end
        end
      end
      serverQueue = owner or serverQueue
    end

    local externalIndex = findCommand(adapter.external[serverQueue], command)
    if externalIndex then
      local entry = table.remove(adapter.external[serverQueue], externalIndex)
      if entry.batchEntry and entry.batchEntry.onRun then entry.batchEntry.onRun() end
      adapter.pulse()
      return
    end

    local active = adapter.active[serverQueue]
    if not active then
      adapter.log("orange", string.format(
        "Achaea ran %s command, but no active command is tracked: %s",
        serverQueue,
        command
      ))
      return
    end

    if active.normalised ~= actual then
      adapter.log("orange", string.format(
        "Achaea ran %s command mismatch; expected '%s', got '%s'",
        serverQueue,
        active.command,
        command
      ))
      return
    end

    adapter.log("green", string.format(
      "Achaea is running %s command: %s",
      serverQueue,
      command
    ))

    local clearing = adapter.prependClears[serverQueue]
    if clearing and clearing.active == active then clearing.ran = true end
    adapter.active[serverQueue] = nil
    adapter.pulse()
  end

  function adapter.onFailed(serverQueue, reason)
    serverQueue = tostring(serverQueue):lower()

    local active = adapter.active[serverQueue]

    if active then
      adapter.log("red", string.format(
        "Achaea queue failed for %s command '%s': %s",
        serverQueue,
        active.command,
        reason or "unknown reason"
      ))
    else
      adapter.log("red", string.format(
        "Achaea queue failed for %s: %s",
        serverQueue,
        reason or "unknown reason"
      ))
    end

    local clearing = adapter.prependClears[serverQueue]
    if clearing and clearing.active == active then clearing.ran = true end
    adapter.active[serverQueue] = nil
    adapter.pulse()
  end

  function adapter.clear(serverQueue)
    serverQueue = tostring(serverQueue):lower()
    adapter.prepended[serverQueue] = nil
    adapter.external[serverQueue] = nil
    local clearing = adapter.prependClears[serverQueue]
    if clearing then clearing.cancelled = true end
    adapter.active[serverQueue] = nil
    adapter.pulse(serverQueue)
  end

  function adapter.clearAll()
    adapter.prepended = {}
    adapter.external = {}
    for _, clearing in pairs(adapter.prependClears) do clearing.cancelled = true end
    for serverQueue, _ in pairs(adapter.active) do
      adapter.active[serverQueue] = nil
    end

    adapter.pulse()
  end

  function adapter.status()
    cecho("<white>Qemistry/Achaea queue adapter status:\n")

    for serverQueue, _ in pairs(adapter.queues) do
      local active = adapter.active[serverQueue]

      if active then
        cecho(string.format(
          "<cyan>%s<white>: active <yellow>%s\n",
          serverQueue,
          active.command
        ))
      else
        cecho(string.format(
          "<cyan>%s<white>: idle\n",
          serverQueue
        ))
      end
    end
  end

  adapter.ensureQueue("eb")
  adapter.ensureQueue("eq")
  adapter.ensureQueue("bal")
  adapter.ensureQueue("class")
  adapter.ensureQueue("ship")
  adapter.ensureQueue("para")
  adapter.ensureQueue("unbound")
  adapter.ensureQueue("stun")
  adapter.ensureQueue("free")
  adapter.ensureQueue("freestand")
  adapter.ensureQueue("full")

  -- These handlers account for queue protocol messages only, not action success.
  if not adapter.prependProtocolInstalled then
    adapter.prependProtocolInstalled = true
    tempRegexTrigger([[^\[System\]: Prepended (.+) to your (\w+) queue\.$]], function()
      adapter.onPrepended(matches[2], matches[3])
    end)
    tempRegexTrigger([[^\[System\]: Queued (\w+) commands cleared\.$]], function()
      adapter.onCleared(matches[2])
    end)
  end

  local maxSlots = 10

  function keneanung.queue.installServerBatches(adapter)
    if adapter.submitBatch then return end

    local add, run = adapter.onAdded, adapter.onRunning
    local cleared, clear, clearAll = adapter.onCleared, adapter.clear, adapter.clearAll
    local doQueue = adapter.doQueue
    local wakeTimer

    function adapter.availableServerSlots()
      local used = 0
      for _ in pairs(adapter.active) do used = used + 1 end
      for _, entries in pairs(adapter.external) do used = used + #entries end
      return math.max(0, maxSlots - used)
    end

    local function wakeQueues()
      if wakeTimer then return end
      wakeTimer = tempTimer(0, function()
        wakeTimer = nil
        adapter.pulse()
      end)
    end

    function adapter.doQueue(queue)
      if adapter.availableServerSlots() > 0 then return doQueue(queue) end
    end

    function adapter.submitBatch(queue, entries, appendTail)
      queue = tostring(queue):lower()
      local existing = adapter.external[queue] or {}
      if #entries == 0 or #entries > adapter.availableServerSlots()
        or adapter.active[queue]
        or #(adapter.clearRequests[queue] or {}) > 0 then return false end

      if appendTail then
        local localQueue = adapter.queues[queue]
        if #existing == 0 or #entries ~= 1 or not entries[1].consumesBalance
          or (localQueue and #localQueue.queue > 0) or #(adapter.prepended[queue] or {}) > 0 then return false end
        for _, entry in ipairs(existing) do
          if not entry.batchEntry or entry.consumesBalance ~= false then return false end
        end
      elseif #existing > 0 then
        return false
      end

      local submitted = {}
      for i, entry in ipairs(entries) do
        if entry.consumesBalance and i ~= #entries then return false end
        submitted[i] = {
          command = entry.command,
          normalised = adapter.normaliseCommand(entry.command),
          consumesBalance = entry.consumesBalance == true,
          batchEntry = entry,
        }
      end
      if adapter.canAdmit and not adapter.canAdmit(queue, submitted[#submitted].consumesBalance) then return false end

      -- Reserve every slot before sending. Existing priority and ordinary actions
      -- will wait for these external reservations to drain on this lane.
      for _, entry in ipairs(submitted) do existing[#existing + 1] = entry end
      adapter.external[queue] = existing
      for _, entry in ipairs(submitted) do
        send("queue add " .. queue .. " " .. entry.command, false)
      end
      return true
    end

    function adapter.appendBatchTail(queue, command)
      return adapter.submitBatch(queue, {{command = command, consumesBalance = true}}, true)
    end

    function adapter.onAdded(command, queue)
      queue = tostring(queue):lower()
      local actual = adapter.normaliseCommand(command)
      for _, entry in ipairs(adapter.external[queue] or {}) do
        if entry.batchEntry and not entry.accepted and entry.normalised == actual then
          entry.accepted = true
          return
        end
      end
      return add(command, queue)
    end

    function adapter.onRunning(queue, command)
      queue = tostring(queue):lower()
      local entries = adapter.external[queue]
      local first = entries and entries[1]
      if first and first.batchEntry and first.normalised == adapter.normaliseCommand(command) then
        table.remove(entries, 1)
        if first.batchEntry.onRun then first.batchEntry.onRun() end
        wakeQueues()
        return
      end
      local result = run(queue, command)
      wakeQueues()
      return result
    end

    local function discardBatch(queue)
      local entries = adapter.external[queue] or {}
      for i = #entries, 1, -1 do
        local entry = entries[i].batchEntry
        local callback = entry and entry.onDiscard
        if callback then callback() end
      end
    end

    function adapter.onCleared(queue)
      queue = tostring(queue):lower()
      local request = (adapter.clearRequests[queue] or {})[1]
      if not (request and request.ownerCancellation) then discardBatch(queue) end
      local result = cleared(queue)
      wakeQueues()
      return result
    end

    function adapter.clear(queue)
      discardBatch(tostring(queue):lower())
      local result = clear(queue)
      wakeQueues()
      return result
    end

    function adapter.clearAll()
      for queue in pairs(adapter.external) do discardBatch(queue) end
      local result = clearAll()
      wakeQueues()
      return result
    end
  end

  keneanung.queue.installServerBatches(adapter)
  raiseEvent("keneanung.queue.qemistry.ready")
end

registerNamedEventHandler("achaea-qemistry-integration", "install", "sysLoadEvent", install)
install()

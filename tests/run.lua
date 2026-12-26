-- Plain Lua 5.5 or 5.4, with a simulated client for the script and window.
local root = arg[0]:match("^(.*)/tests/run%.lua$") or "."
package.path = root .. "/dpsmeter/?.lua;" .. root .. "/tests/?.lua;" .. package.path

local passed, failed = 0, 0
local current = ""

function check(cond, what)
  if cond then
    passed = passed + 1
  else
    failed = failed + 1
    print(string.format("FAIL [%s] %s\n  %s", current, what or "", debug.traceback("", 2):match("\n[^\n]*\n([^\n]*)")))
  end
end

function eq(a, b, what)
  check(a == b, (what or "") .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
end

function case(name, fn)
  current = name
  local ok, err = pcall(fn)
  if not ok then
    failed = failed + 1
    print("ERROR [" .. name .. "] " .. tostring(err))
  end
end

for _, file in ipairs({ "test_parse", "test_fights", "test_rates", "test_roster", "test_history",
    "test_report", "test_script", "test_ui", "test_charm", "test_support", "test_healing", "test_recap", "test_incoming",
    "test_skills", "test_evidence", "test_compare", "test_library", "test_review_ui" }) do
  require(file)
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)

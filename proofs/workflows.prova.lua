--- Proofs for the workflows typescript-ci-library renders (docs/design/workflows.md).
---
--- Each test reads a render of THIS checkout (archetype.lua renders the library standalone), so a
--- change is checked before the library's `v1` tag moves to every TypeScript service archetype.

local D = "docs/design/workflows.md#"
local WORKFLOWS = { ".github/workflows/build.yaml", ".github/workflows/promote.yaml" }

local rendered = prova.fixture("typescript-ci:render", Scope.File, function(ctx)
  return archetect.render{
    source = ".",
    answers = { ["project-name"] = "example-service" },
    defaults = true,
    destination = ctx:tempdir("typescript-ci-render"),
  }
end)

local function build_workflow(t)
  return yaml.decode(fs.read(t:use(rendered).path .. "/.github/workflows/build.yaml"))
end

-- A bare `on:` key decodes as boolean true in some YAML readers; accept either spelling.
local function triggers(wf)
  return wf[true] or wf["on"] or {}
end

-- Every step that calls an action, across both workflows: { file, job, uses, with }.
local function steps(root)
  local out = {}
  for _, rel in ipairs(WORKFLOWS) do
    local wf = yaml.decode(fs.read(root .. "/" .. rel))
    for job_name, job in pairs(wf.jobs or {}) do
      for _, step in ipairs(job.steps or {}) do
        if step.uses then
          out[#out + 1] = { file = rel, job = job_name, uses = step.uses, with = step.with or {} }
        end
      end
    end
  end
  table.sort(out, function(a, b) return a.file .. a.job .. a.uses < b.file .. b.job .. b.uses end)
  return out
end

prova.test("renders exactly the build and promote workflows", { covers = { D .. "renders-two-workflows" } },
  function(t)
    local root = t:use(rendered).path
    local files = {}
    for _, p in ipairs(fs.glob(root, "**/*")) do
      -- The glob matches directories too; only a file reads.
      if pcall(fs.read, p) then files[#files + 1] = p:sub(#root + 2) end
    end
    table.sort(files)
    t:expect(files):equals(WORKFLOWS)

    -- Each name is matched to the end of its line, so a suffixed name (example-service-x) doesn't
    -- pass as a prefix. The marker loop below can't catch a broken `{{ project-name }}`, since it
    -- skips `{{` for GitHub's `${{`.
    for _, rel in ipairs(WORKFLOWS) do
      local text = fs.read(root .. "/" .. rel)
      t:expect(text, rel .. " IMAGE_NAME"):contains("IMAGE_NAME: example-service\n")
      t:expect(text, rel .. " APPLICATION_NAME"):contains("APPLICATION_NAME: example-service\n")
      t:expect(text, rel .. " has no surviving template marker"):never():contains("{%")
      t:expect(text, rel .. " has no surviving raw marker"):never():contains("endraw")
    end
  end)

-- The one finding the claim excepts: SC2086 on the manifest step's `${SOURCES}` word split.
local function known_finding(err, build_text)
  if err.filepath ~= WORKFLOWS[1] or not err.message:find("SC2086", 1, true) then return false end
  -- The finding points at the step's `run:` line; the step's name sits on a line just above it.
  local lines = {}
  for line in (build_text .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  for i = err.line - 1, math.max(1, err.line - 3), -1 do
    if lines[i] and lines[i]:find("name: Assemble the multi-arch manifest", 1, true) then return true end
  end
  return false
end

prova.test("both workflows pass actionlint, shellcheck included, but the one known finding", {
  covers = { D .. "actionlint-clean" }, requires = { "docker" },
}, function(t)
  local root = t:use(rendered).path
  -- actionlint 1.7.7 in its own image, which carries shellcheck, pinned to its digest. Paths are
  -- passed explicitly: the render is not a git repository, so actionlint can't discover them.
  -- The image runs as its own `guest` user, and Prova's tempdir is owner-only (0700), so the
  -- container runs as this user instead, or it can't read the render on a Linux runner.
  local id = shell.run({ "id", "-u" }).stdout:gsub("%s+", "") .. ":" .. shell.run({ "id", "-g" }).stdout:gsub("%s+", "")
  local r = shell.run({ "docker", "run", "--rm", "--user", id, "-v", root .. ":/repo", "-w", "/repo",
    "rhysd/actionlint@sha256:887a259a5a534f3c4f36cb02dca341673c6089431057242cdc931e9f133147e9",
    "-format", "{{json .}}", WORKFLOWS[1], WORKFLOWS[2] })
  -- 0 is clean, 1 is findings; anything else (2 bad flags, 3 a crash) is no verdict at all.
  t:expect(r.code == 0 or r.code == 1, "actionlint ran (exit " .. r.code .. "): " .. r.stderr):is_true()
  local findings = json.decode(r.stdout ~= "" and r.stdout or "[]") or {}
  t:expect(r.code == 1, "exit code agrees with the findings"):equals(#findings > 0)
  local build_text = fs.read(root .. "/" .. WORKFLOWS[1])
  for _, err in ipairs(findings) do
    t:expect(known_finding(err, build_text),
      err.filepath .. ":" .. err.line .. ": " .. err.message):is_true()
  end
end)

prova.test("every action is pinned to a major-version tag", { covers = { D .. "actions-on-major-tags" } },
  function(t)
    local all = steps(t:use(rendered).path)
    t:expect(#all > 0, "the workflows call actions"):is_true()
    for _, s in ipairs(all) do
      t:expect(s.uses, s.file .. " " .. s.job):matches("^[%w_.-]+/[%w_.-]+@v%d+$")
    end
  end)

prova.test("GitHub's own actions are on their Node 24 majors", { covers = { D .. "node24-majors" } },
  function(t)
    local floor = { ["actions/checkout"] = 5, ["actions/upload-artifact"] = 6, ["actions/download-artifact"] = 7 }
    local seen = {}
    for _, s in ipairs(steps(t:use(rendered).path)) do
      local name, major = s.uses:match("^([^@]+)@v(%d+)$")
      if name and floor[name] then
        seen[name] = true
        t:expect(tonumber(major) >= floor[name], s.uses .. " is at least v" .. floor[name]):is_true()
      end
    end
    for name in pairs(floor) do t:expect(seen[name], name .. " is called"):is_true() end
  end)

-- An action's declared inputs at a tag, read from its action.yml (or action.yaml) on GitHub.
local manifests = {}
local function action_inputs(uses)
  if manifests[uses] then return manifests[uses] end
  local repo, ref = uses:match("^([^@]+)@(.+)$")
  for _, name in ipairs({ "action.yml", "action.yaml" }) do
    local res = http.get("https://raw.githubusercontent.com/" .. repo .. "/" .. ref .. "/" .. name)
    if res.status == 200 then
      manifests[uses] = (yaml.decode(res.body) or {}).inputs or {}
      return manifests[uses]
    end
  end
  error("no action.yml for " .. uses, 0)
end

prova.test("every input passed is one the action declares, and every required one is passed", {
  covers = { D .. "inputs-match-actions" },
}, function(t)
  for _, s in ipairs(steps(t:use(rendered).path)) do
    local declared = action_inputs(s.uses)
    local where = s.file .. " " .. s.job .. " " .. s.uses
    for key in pairs(s.with) do
      t:expect(declared[key] ~= nil, where .. " declares input `" .. key .. "`"):is_true()
    end
    for key, spec in pairs(declared) do
      if type(spec) == "table" and spec.required == true and spec.default == nil then
        t:expect(s.with[key] ~= nil, where .. " is passed required input `" .. key .. "`"):is_true()
      end
    end
  end
end)

prova.test("the build job sets up pnpm, cuts on main with cut-tag v1, then builds", {
  covers = { D .. "pnpm-toolchain-steps" },
}, function(t)
  local job = build_workflow(t).jobs.build
  -- Each step's position in the job, by the action it uses.
  local at = {}
  for i, step in ipairs(job.steps or {}) do
    local name, ref = (step.uses or ""):match("^([^@]+)@(.+)$")
    if name and not at[name] then at[name] = { i = i, step = step, ref = ref } end
  end
  local setup, cut, build = at["p6m-actions/js-pnpm-setup"], at["p6m-actions/js-pnpm-cut-tag"], at["p6m-actions/js-pnpm-build"]
  t:expect(setup, "a js-pnpm-setup step"):never():is_nil()
  t:expect(cut, "a js-pnpm-cut-tag step"):never():is_nil()
  t:expect(build, "a js-pnpm-build step"):never():is_nil()
  t:expect(cut.ref, "the cut is on the action's v1 major"):equals("v1")
  t:expect(cut.step["if"], "the cut runs on main only"):equals("github.ref_name == 'main'")
  t:expect(setup.i < cut.i and cut.i < build.i, "setup, cut, build in that order"):is_true()
end)

prova.test("the build workflow triggers once per change", { covers = { D .. "one-build-per-change" } },
  function(t)
    local on = triggers(build_workflow(t))
    t:expect(on.push and on.push.branches, "push filters branches"):never():is_nil()
    t:expect(table.concat(on.push.branches, ","), "push builds main only"):equals("main")
    t:expect(on.pull_request ~= nil, "pull_request builds the merge ref"):is_true()
    t:expect(on.workflow_dispatch ~= nil, "workflow_dispatch covers manual runs"):is_true()
  end)

prova.test("images build for the org's platforms on native runners, never qemu", {
  covers = { D .. "native-platforms" },
}, function(t)
  local jobs = build_workflow(t).jobs
  local resolve
  for _, step in ipairs(jobs.platforms and jobs.platforms.steps or {}) do
    if step.id == "resolve" then resolve = step end
  end
  t:expect(resolve, "a `platforms` job with an `id: resolve` step"):never():is_nil()
  local run = resolve.run or ""
  t:expect(run:find("vars%.P6M_IMAGE_PLATFORMS%s*||%s*[\"']linux/amd64,%s*linux/arm64[\"']") ~= nil,
    "org variable, both-platform default"):is_true()
  t:expect(run:find("runner[\"']?%s*:%s*[\"']?ubuntu%-24%.04%-arm") ~= nil,
    "arm64 maps to a native arm runner"):is_true()
  t:expect(jobs.image and jobs.image["runs-on"], "image job runner"):equals("${{ matrix.runner }}")
  for name, job in pairs(jobs) do
    for _, step in ipairs(job.steps or {}) do
      t:expect(step.uses or "", name .. " job sets up qemu"):never():contains("setup-qemu")
    end
  end
end)

prova.test("a manual release is the same pipeline at a chosen version level", {
  covers = { D .. "release-is-the-pipeline" },
}, function(t)
  local wf = build_workflow(t)
  local dispatch = triggers(wf).workflow_dispatch or {}
  local input = dispatch.inputs and dispatch.inputs["version-level"]
  t:expect(input, "a version-level dispatch input"):never():is_nil()
  t:expect(table.concat(input.options or {}, ","), "the levels"):equals("patch,minor,major")
  local cut
  for _, step in ipairs(wf.jobs.build.steps or {}) do
    if step.uses and step.uses:find("cut%-tag") then cut = step end
  end
  t:expect(cut, "a cut-tag step in the build job"):never():is_nil()
  t:expect((cut.with or {})["version-level"], "the cut step wires the input")
    :equals("${{ inputs.version-level || 'patch' }}")
end)

-- Runs the rendered manifest step's script as the runner does (bash -eo pipefail), with `docker`
-- stubbed to record its calls and `${{ }}` expressions replaced by fixed values.
local STUB_DOCKER = [[#!/bin/sh
echo "$*" >> "$CALLS"
[ "$3" = inspect ] && echo '{}'
exit 0
]]

local function manifest_step(t, digests, label)
  local wf = build_workflow(t)
  local script
  for _, job in pairs(wf.jobs or {}) do
    for _, step in ipairs(job.steps or {}) do
      if step.id == "manifest" then script = step.run end
    end
  end
  t:expect(script, "build.yaml has a step with id `manifest`"):never():is_nil()
  script = script:gsub("%${{[^}]*}}", "x")

  local dir = t:tempdir(label)
  local temp, bin = dir .. "/runner", dir .. "/bin"
  fs.mkdir(temp .. "/digests")
  fs.mkdir(bin)
  fs.write(bin .. "/docker", STUB_DOCKER)
  shell.run({ "chmod", "+x", bin .. "/docker" }, { check = true })
  for i, d in ipairs(digests) do fs.write(temp .. "/digests/digest-" .. i .. ".txt", d .. "\n") end
  fs.write(dir .. "/step.sh", script)
  fs.write(dir .. "/calls", "")
  fs.write(dir .. "/output", "")
  local r = shell.run({ "bash", "--noprofile", "--norc", "-eo", "pipefail", dir .. "/step.sh" }, {
    env = { PATH = bin .. ":" .. os.getenv("PATH"), RUNNER_TEMP = temp, CALLS = dir .. "/calls",
      GITHUB_OUTPUT = dir .. "/output" },
  })
  return r, fs.read(dir .. "/calls")
end

prova.test("the manifest takes every platform digest, and fails without them", {
  covers = { D .. "manifest-needs-every-digest" },
}, function(t)
  local ok, calls = manifest_step(t, { "sha256:aaa", "sha256:bbb" }, "two")
  t:expect(ok.code, ok.stdout .. ok.stderr):equals(0)
  local repo = "x/x-docker-local/applications/x"
  t:expect(calls):contains("imagetools create -t " .. repo .. ":x " .. repo .. "@sha256:aaa " .. repo .. "@sha256:bbb\n")

  local missing, none = manifest_step(t, {}, "none")
  t:expect(missing.code, "no digest files fails the step"):never():equals(0)
  t:expect(none, "no manifest is created"):never():contains("imagetools create")
end)

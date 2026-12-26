#!/bin/sh
set -eu

project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
helper=${1:-"$project_root/.build/ProjectControl.app/Contents/Helpers/project-control-mcp"}

if [ ! -x "$helper" ]; then
    echo "MCP helper is missing or not executable: $helper" >&2
    exit 66
fi
if [ ! -x /usr/bin/ruby ]; then
    echo "The built-in Ruby runtime is required for bounded MCP JSON verification." >&2
    exit 69
fi

/usr/bin/ruby - "$helper" <<'RUBY'
require "json"
require "open3"

helper = ARGV.fetch(0)
# The newest MCP revision the helper implements. A supported request is echoed;
# an unsupported older or newer request is answered with this revision.
latest_version = "2025-11-25"
expected_names = [
  "project_control_get_evidence",
  "project_control_get_project",
  "project_control_list_attention",
  "project_control_list_projects"
]

def run_session(helper, requested_version)
  requests = [
    {
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: {
        protocolVersion: requested_version,
        capabilities: {},
        clientInfo: { name: "release-smoke", version: "1" }
      }
    },
    {
      jsonrpc: "2.0",
      method: "notifications/initialized",
      params: {}
    },
    {
      jsonrpc: "2.0",
      id: 2,
      method: "tools/list",
      params: {}
    }
  ].map { |value| JSON.generate(value) }.join("\n") + "\n"

  stdout_data = +""
  stderr_data = +""
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10.0
  wait_thread = nil

  begin
    Open3.popen3(helper) do |stdin, stdout, stderr, waiter|
      wait_thread = waiter
      stdin.write(requests)
      stdin.close
      streams = {
        stdout => [stdout_data, 1_048_576, "stdout"],
        stderr => [stderr_data, 65_536, "stderr"]
      }

      until streams.empty?
        remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        raise "MCP helper exceeded the ten-second smoke deadline" if remaining <= 0
        ready = IO.select(streams.keys, nil, nil, [remaining, 0.25].min)
        next if ready.nil?

        ready.first.each do |stream|
          destination, maximum, label = streams.fetch(stream)
          chunk = stream.read_nonblock(16_384, exception: false)
          case chunk
          when :wait_readable
            next
          when nil
            stream.close
            streams.delete(stream)
          else
            destination << chunk
            raise "MCP helper #{label} exceeded #{maximum} bytes" \
              if destination.bytesize > maximum
          end
        end
      end

      remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
      raise "MCP helper exceeded the ten-second smoke deadline" if remaining <= 0
      unless waiter.join(remaining)
        raise "MCP helper exceeded the ten-second smoke deadline"
      end
      raise "MCP helper exited unsuccessfully" unless waiter.value.success?
    end
  rescue StandardError
    if wait_thread&.alive?
      Process.kill("KILL", wait_thread.pid) rescue nil
      wait_thread.join rescue nil
    end
    warn stderr_data unless stderr_data.empty?
    raise
  end

  lines = stdout_data.lines(chomp: true).reject(&:empty?)
  raise "MCP helper returned an unexpected response count" unless lines.length == 2
  lines.map { |line| JSON.parse(line) }
end

begin
  {
    latest_version => latest_version,
    "2025-03-26" => "2025-03-26",
    "2099-01-01" => latest_version
  }.each do |requested_version, expected_version|
    initialize_response, tools_response = run_session(helper, requested_version)

    unless initialize_response["jsonrpc"] == "2.0" &&
           initialize_response["id"] == 1 &&
           initialize_response.dig("result", "protocolVersion") == expected_version &&
           initialize_response.dig("result", "serverInfo", "name") == "project-control"
      raise "MCP initialize response for #{requested_version} did not negotiate #{expected_version}"
    end

    tools = tools_response.dig("result", "tools")
    unless tools_response["jsonrpc"] == "2.0" &&
           tools_response["id"] == 2 &&
           tools.is_a?(Array) &&
           tools.length == 4 &&
           tools.map { |tool| tool["name"] }.sort == expected_names &&
           tools.all? { |tool|
             annotations = tool["annotations"]
             annotations.is_a?(Hash) &&
               annotations["readOnlyHint"] == true &&
               annotations["destructiveHint"] == false
           }
      raise "MCP tool list did not match the exact read-only contract"
    end
  end
rescue StandardError => error
  warn error.message
  exit 1
end
RUBY

echo "Bundled MCP helper protocol smoke passed."

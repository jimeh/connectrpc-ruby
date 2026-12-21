# frozen_string_literal: true

module Bench
  # The HTTP/2 engine of connectrpc-async a Ruby side runs, per role
  # (docs/plans/http2-engine.md, D2). The harness requests one by setting
  # VARIABLE and then asks the process which engine it really uses, so a side
  # that fell back to another engine never passes as the requested one.
  module Engine
    VARIABLE = "CONNECTRPC_ASYNC_H2_ENGINE"
    NAMES = %w[upstream owned].freeze
    DEFAULT = "upstream"
    ROLES = %w[client server].freeze
    # The engine each role runs for a requested name, as connectrpc-async's
    # selector maps it: owned has no client engine yet.
    SELECTIONS = {
      "upstream" => { "client" => "upstream", "server" => "upstream" }.freeze,
      "owned" => { "client" => "upstream", "server" => "owned" }.freeze
    }.freeze
    # Packages whose bundle has no engine gem for a requested name.
    UNSERVED = { "owned" => { falcon: "which serves the Async host only" }.freeze }.freeze

    module_function

    # Why `package` cannot run the engine `name`, or nil.
    def refusal(name, package)
      reason = UNSERVED.fetch(name, {})[package]
      reason && "the #{package} package does not run the #{name} engine, #{reason}; " \
                "leave out the Falcon entries or request #{DEFAULT}"
    end

    # The engine `role` runs when `name` is requested.
    def for_role(name, role) = SELECTIONS.fetch(name).fetch(role)

    # Role => engine name in this process, or nil without connectrpc-async.
    # A revision without the selector has only the upstream engine.
    def observed
      return unless defined?(::ConnectRPC::Async) && ::ConnectRPC::Async.const_defined?(:Internal)

      internal = ::ConnectRPC::Async.const_get(:Internal)
      selector = internal.const_get(:H2) if internal.const_defined?(:H2, false)
      ROLES.to_h { |role| [role, selector ? selector.engine(role.to_sym).to_s : DEFAULT] }
    end

    # Why a side's observed engines break the requested ones (role => name),
    # or nil when they match.
    def mismatch(requested, observed)
      role, name = requested.to_h.find { |wanted, engine| observed.to_h[wanted] != engine }
      return unless role

      "its HTTP/2 #{role} role uses the #{observed.to_h[role] || 'unreported'} engine, not the requested #{name}"
    end
  end
end

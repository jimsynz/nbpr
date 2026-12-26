defmodule NBPR.BrPackage do
  @moduledoc """
  The macro every NBPR package uses.

  ## Daemonless example

      defmodule NBPR.Jq do
        use NBPR.BrPackage,
          version: 1,
          br_package: "jq",
          description: "Lightweight JSON processor",
          homepage: "https://jqlang.github.io/jq/",
          build_opts: [
            oniguruma: [
              type: :boolean,
              default: true,
              br_flag: "BR2_PACKAGE_JQ_ONIGURUMA",
              doc: "Enable Oniguruma regex support"
            ]
          ]
      end

  ## Daemon-bearing example

      defmodule NBPR.Dnsmasq do
        use NBPR.BrPackage,
          version: 1,
          br_package: "dnsmasq",
          description: "Lightweight DHCP/DNS server",
          daemons: [
            dnsmasq: [
              path: "/usr/sbin/dnsmasq",
              opts: [
                config_file: [type: :string, required: true, flag: "--conf-file"],
                keep_in_foreground: [type: :boolean, default: true, flag: "--keep-in-foreground"]
              ]
            ]
          ]
      end

  Each declared daemon emits a nested module (`NBPR.Dnsmasq.Dnsmasq` above) with
  `child_spec/1`, `start_link/1`, and `argv/1`. Users add the daemon module to
  their own supervision tree.

  ## Argv assembly

  The default argv builder zips each runtime opt with its declared `:flag`:
  booleans emit the flag if `true` (nothing if `false`); lists repeat the flag
  for each item (nothing if empty); other values emit `[flag, to_string(value)]`.
  For daemons whose argv has subcommands, positional arguments or
  comma-separated lists, override with `argv_template:` in the daemon spec —
  any MFA tuple `{module, fun, extra_args}` whose function returns a list of
  strings.
  """

  alias NBPR.Package
  alias NBPR.Package.Daemon

  @current_version 1

  @runtime_env_placeholders ["NBPR_PRIV"]

  @use_opts_schema NimbleOptions.new!(
                     version: [
                       type: {:in, [@current_version]},
                       required: true,
                       doc: "Schema version. Must be #{@current_version}."
                     ],
                     br_package: [
                       type: :string,
                       doc:
                         "Mainline Buildroot package name. Mutually exclusive with `:br_external_path`."
                     ],
                     br_external_path: [
                       type: :string,
                       doc:
                         "Path to a vendored BR external tree. Mutually exclusive with `:br_package`."
                     ],
                     br_packages: [
                       type: {:list, :string},
                       default: [],
                       doc:
                         "The Buildroot packages to build from a vendored tree, in dependency order, when there is more than one — a runtime, its driver and its firmware, say. Each is enabled, built and harvested, and their outputs merge into one artefact. Only valid with `:br_external_path`. Leave it unset for a tree holding one package named after this one, which is what `:br_external_path` alone builds."
                     ],
                     rootfs_paths: [
                       type: {:list, :string},
                       default: [],
                       doc:
                         "Subtrees of the package's target output that go to the real root filesystem instead of the package's `priv`, relative to `/`: `\"lib/firmware\"` for firmware a driver loads at probe time, since the kernel's loader searches only `/lib/firmware`. `\"usr/lib\"` puts shared libraries on the dynamic loader's default path, which is what a NIF linking them needs: the `LD_LIBRARY_PATH` that NBPR exports at boot never reaches a NIF's `dlopen`. **Routed files share the rootfs with every other package** and with the system. `mix nbpr.fetch` refuses a path that two packages route with different contents, or that the system's rootfs already has."
                     ],
                     upstream_version: [
                       type: :string,
                       doc:
                         "Buildroot's literal version string, for a package whose Hex version had to be decoupled from it. Set this only when hex.pm cannot hold the upstream version at all — a git-describe snapshot like `0.6.1-103-g6dd5d33` is the case it exists for. Leave it unset otherwise: the Hex version then *is* the upstream version and a second copy is only something to keep in step. It joins the artefact cache key, so a Buildroot bump invalidates prebuilt artefacts even when the Hex version hasn't moved."
                     ],
                     description: [
                       type: :string,
                       required: true,
                       doc: "Short package description."
                     ],
                     homepage: [type: :string, doc: "Project homepage URL."],
                     build_opts: [
                       type: :keyword_list,
                       default: [],
                       doc:
                         "Build-time options schema (NimbleOptions plus per-option `:br_flag`). A `:br_flag` is a kconfig symbol, or a list of them when one option has to set several — Buildroot's virtual packages need that, since enabling JPEG means `BR2_PACKAGE_JPEG` *and* a provider from the `choice` beneath it."
                     ],
                     daemons: [
                       type: :keyword_list,
                       default: [],
                       doc: "Daemon definitions."
                     ],
                     kernel_modules: [
                       type: {:list, :string},
                       default: [],
                       doc:
                         "Out-of-tree kernel modules. Triggers generation of an Application that loads each module at boot on Nerves targets via `NBPR.Runtime.load_kernel_module!/2`. Packages declaring this must also depend on `:nbpr_kmod`, which ships the `insmod`/`modinfo` tools the loader needs (stock Nerves systems don't include them)."
                     ],
                     runtime_env: [
                       type: {:list, {:tuple, [:string, :string]}},
                       default: [],
                       doc:
                         "Environment variables exported into the BEAM env at boot (so child processes spawned via MuonTrap or `System.cmd/2` inherit them). Values may interpolate `${NBPR_PRIV}`, which expands to this package's priv dir — e.g. `{\"XTABLES_LIBDIR\", \"${NBPR_PRIV}/usr/lib/xtables\"}` so `iptables` finds its extension objects. Multiple packages setting the same var are colon-joined, like `PATH`."
                     ],
                     unsupported_libc: [
                       type: {:list, {:in, [:gnu, :musl]}},
                       default: [],
                       doc:
                         "C libraries this package cannot be built against. Combinations involving them are dropped from the CI prebuild matrix, and `mix nbpr.build` refuses them with an explanation rather than letting Buildroot fail deep in a compile. For upstream code that genuinely doesn't build on a libc — not for something we could fix by carrying a patch."
                     ],
                     artifact_sites: [
                       type: {:list, {:tuple, [{:in, [:github_releases, :ghcr, :oci]}, :string]}},
                       default: [],
                       doc:
                         "Where to fetch prebuilt artefact tarballs. Supports `{:oci, \"registry.example.com/<owner>\"}`, as well as `{:ghcr, \"ghcr.io/<owner>\"}` and `{:github_releases, \"<owner>/<repo>\"}`. Sites are tried in order; first one to resolve and download wins."
                     ],
                     targets: [
                       type: {:list, :atom},
                       default: [],
                       doc:
                         "The Nerves targets the CI prebuild matrix builds this package for, e.g. `[:rpi5]`. Empty, the default, means every target in the workspace. For hardware-specific packages — a PCIe driver for one board's slot, an SoC accelerator — where an artefact for every other board is CI time spent on something nobody can use. It narrows prebuilding only: a consumer on another target still gets a source build."
                     ],
                     redistribute: [
                       type: :boolean,
                       default: true,
                       doc:
                         "Set to `false` when the built artefact holds files we may not redistribute, such as a vendor firmware blob whose licence only lets a purchaser ship it. The package is never prebuilt by CI and declares no `artifact_sites:`, so every consumer source-builds it and their own Buildroot downloads those files. A project registry (see `NBPR.Artifact.Registry`) still caches it: that copy is the consumer's, under their licence. Broader than Buildroot's `<PKG>_REDISTRIBUTE = NO`, which covers only the package's source and still lets the binaries ship."
                     ]
                   )

  @daemon_spec_schema NimbleOptions.new!(
                        path: [
                          type: :string,
                          required: true,
                          doc: "Path to the binary inside the rootfs."
                        ],
                        opts: [
                          type: :keyword_list,
                          default: [],
                          doc: "Runtime opts schema (NimbleOptions plus per-option `:flag`)."
                        ],
                        argv_template: [
                          type: {:tuple, [:atom, :atom, {:list, :any}]},
                          default: {__MODULE__, :default_argv, []},
                          doc: "MFA tuple producing the argv list from validated opts."
                        ]
                      )

  defmacro __using__(opts) do
    {evaluated_opts, _binding} = Code.eval_quoted(opts, [], __CALLER__)
    package = build_metadata!(evaluated_opts, __CALLER__.module)

    daemon_modules = Enum.map(package.daemons, &daemon_module_ast(&1, package))
    application_module = application_module_ast(package, __CALLER__.module)

    quote do
      @nbpr_package unquote(Macro.escape(package))

      @doc """
      Returns the `NBPR.Package` metadata struct for this package.
      """
      @spec __nbpr_package__() :: NBPR.Package.t()
      def __nbpr_package__, do: @nbpr_package

      unquote_splicing(daemon_modules)
      unquote(application_module)
    end
  end

  @doc false
  @spec build_metadata!(keyword(), module()) :: Package.t()
  def build_metadata!(use_opts, caller_module) do
    validated = NimbleOptions.validate!(use_opts, @use_opts_schema)
    validate_br_source!(validated)
    validate_rootfs_paths!(validated[:rootfs_paths])
    validate_runtime_env!(validated[:runtime_env])
    validate_redistribute!(validated)

    {build_opts_clean, build_opt_extensions} =
      split_extensions(validated[:build_opts], [:br_flag])

    daemons = Enum.map(validated[:daemons], &build_daemon!(&1, caller_module))

    %Package{
      name: derive_name(caller_module),
      version: validated[:version],
      module: caller_module,
      description: validated[:description],
      homepage: validated[:homepage],
      br_package: validated[:br_package],
      br_external_path: validated[:br_external_path],
      br_packages: validated[:br_packages],
      rootfs_paths: validated[:rootfs_paths],
      upstream_version: validated[:upstream_version],
      build_opts: build_opts_clean,
      build_opt_extensions: build_opt_extensions,
      daemons: daemons,
      kernel_modules: validated[:kernel_modules],
      runtime_env: validated[:runtime_env],
      unsupported_libc: validated[:unsupported_libc],
      artifact_sites: validated[:artifact_sites],
      targets: validated[:targets],
      redistribute: validated[:redistribute]
    }
  end

  @doc """
  Default argv builder. Zips each opt with its `:flag` extension; booleans emit
  the flag-only form, lists repeat the flag for each item, other values emit
  `[flag, to_string(value)]`, opts without a `:flag` mapping or with a `nil` value
  (unset, no schema default) are dropped.
  """
  @spec default_argv(keyword(), %{atom() => String.t()}) :: [String.t()]
  def default_argv(validated_opts, opt_flags) do
    Enum.flat_map(validated_opts, fn {opt_name, value} ->
      case {Map.get(opt_flags, opt_name), value} do
        {nil, _} -> []
        {_, nil} -> []
        {_, false} -> []
        {flag, true} -> [flag]
        {flag, values} when is_list(values) -> Enum.flat_map(values, &[flag, to_string(&1)])
        {flag, value} -> [flag, to_string(value)]
      end
    end)
  end

  defp build_daemon!({name, spec}, caller_module) do
    spec = NimbleOptions.validate!(spec, @daemon_spec_schema)
    {opts_clean, ext_map} = split_extensions(spec[:opts], [:flag])
    opt_flags = Enum.into(ext_map, %{}, fn {opt_name, ext} -> {opt_name, Map.get(ext, :flag)} end)

    _validated_schema = NimbleOptions.new!(opts_clean)

    %Daemon{
      name: name,
      module: Module.concat([caller_module, name |> Atom.to_string() |> Macro.camelize()]),
      path: spec[:path],
      opts: opts_clean,
      opt_flags: opt_flags,
      argv_template: spec[:argv_template]
    }
  end

  defp validate_br_source!(validated) do
    case {validated[:br_package], validated[:br_external_path], validated[:br_packages]} do
      {nil, nil, _} ->
        raise ArgumentError,
              "NBPR.BrPackage: must specify exactly one of :br_package or :br_external_path"

      {pkg, path, _} when is_binary(pkg) and is_binary(path) ->
        raise ArgumentError,
              "NBPR.BrPackage: :br_package and :br_external_path are mutually exclusive"

      {pkg, nil, [_ | _]} when is_binary(pkg) ->
        raise ArgumentError,
              "NBPR.BrPackage: :br_packages is only valid with :br_external_path; " <>
                "a mainline :br_package builds exactly itself"

      _ ->
        :ok
    end
  end

  # Each entry is joined onto the package's target tree and onto the rootfs
  # overlay, so anything that could escape either is refused at compile time.
  defp validate_rootfs_paths!(paths) do
    Enum.each(paths, fn path ->
      if path == "" or Path.type(path) != :relative or ".." in Path.split(path) do
        raise ArgumentError,
              "NBPR.BrPackage: rootfs_paths entries must be relative paths under / " <>
                "with no `..`, like \"lib/firmware\"; got #{inspect(path)}"
      end
    end)
  end

  # Both options only mean something for a prebuilt artefact, which a package
  # that can't be redistributed never has.
  defp validate_redistribute!(validated) do
    conflicting = Enum.find([:artifact_sites, :targets], &(validated[&1] != []))

    if validated[:redistribute] == false and conflicting do
      raise ArgumentError,
            "NBPR.BrPackage: :#{conflicting} has no effect with `redistribute: false`, " <>
              "since the package is never prebuilt; remove it"
    end
  end

  defp validate_runtime_env!(runtime_env) do
    Enum.each(runtime_env, fn {var, template} ->
      ~r/\$\{([^}]+)\}/
      |> Regex.scan(template, capture: :all_but_first)
      |> List.flatten()
      |> Enum.each(fn name ->
        unless name in @runtime_env_placeholders do
          allowed = Enum.map_join(@runtime_env_placeholders, ", ", &"${#{&1}}")

          raise ArgumentError,
                "NBPR.BrPackage: runtime_env #{inspect(var)} references unknown " <>
                  "placeholder ${#{name}}; allowed: #{allowed}"
        end
      end)
    end)
  end

  defp split_extensions(schema, extension_keys) do
    Enum.map_reduce(schema, %{}, fn {opt_name, opt_spec}, acc ->
      {extracted, remaining} = Keyword.split(opt_spec, extension_keys)
      {{opt_name, remaining}, Map.put(acc, opt_name, Map.new(extracted))}
    end)
  end

  defp derive_name(module) do
    module
    |> Module.split()
    |> List.last()
    |> Macro.underscore()
    |> String.to_atom()
  end

  defp daemon_module_ast(%Daemon{} = daemon, %Package{} = package) do
    moduledoc = build_daemon_moduledoc(daemon)
    otp_app = String.to_atom("nbpr_#{package.name}")

    quote do
      defmodule unquote(daemon.module) do
        @moduledoc unquote(moduledoc)

        @otp_app unquote(otp_app)
        @path_in_priv unquote(strip_leading_slash(daemon.path))
        @runtime_opts_schema unquote(Macro.escape(daemon.opts))
        @opt_flags unquote(Macro.escape(daemon.opt_flags))
        @argv_template unquote(Macro.escape(daemon.argv_template))

        @doc """
        Supervisor child spec — call `start_link/1` with the runtime opts.
        """
        @spec child_spec(keyword()) :: Supervisor.child_spec()
        def child_spec(opts) do
          %{
            id: __MODULE__,
            start: {__MODULE__, :start_link, [opts]}
          }
        end

        @doc """
        Validates `opts`, builds the argv, and starts the daemon under MuonTrap.

        Resolves the binary path through `:code.priv_dir/1` so the daemon
        runs from the package's `priv/` rather than a global rootfs path.
        """
        @spec start_link(keyword()) :: GenServer.on_start()
        def start_link(opts) do
          MuonTrap.Daemon.start_link(binary_path(), argv(opts), [])
        end

        @doc """
        Returns the resolved binary path under the package's priv dir.
        """
        @spec binary_path() :: String.t()
        def binary_path do
          case :code.priv_dir(@otp_app) do
            {:error, _} ->
              raise "priv dir not found for #{inspect(@otp_app)}; " <>
                      "is the package loaded as an OTP application?"

            path ->
              Path.join(to_string(path), @path_in_priv)
          end
        end

        @doc """
        Returns the argv list that `start_link/1` would invoke. Validates `opts`
        against the runtime schema. Useful for inspection and testing.
        """
        @spec argv(keyword()) :: [String.t()]
        def argv(opts) do
          validated = NimbleOptions.validate!(opts, @runtime_opts_schema)

          ordered =
            for {opt_name, _spec} <- @runtime_opts_schema, do: {opt_name, validated[opt_name]}

          {mod, fun, extras} = @argv_template
          apply(mod, fun, [ordered, @opt_flags | extras])
        end
      end
    end
  end

  defp strip_leading_slash("/" <> rest), do: rest
  defp strip_leading_slash(other), do: other

  defp application_module_ast(%Package{kernel_modules: []}, _caller_module), do: nil

  defp application_module_ast(%Package{kernel_modules: kmods} = package, caller_module) do
    app_module = Module.concat([caller_module, "Application"])
    otp_app = String.to_atom("nbpr_#{package.name}")

    quote do
      defmodule unquote(app_module) do
        @moduledoc """
        Auto-generated Application that loads kernel modules at boot via
        `NBPR.Runtime.load_kernel_module!/2` (requires the `:nbpr_kmod`
        dependency for its `insmod`/`modinfo` tools). No-op when not running
        on a Nerves target, so `mix test` and dev workflows are unaffected.
        `stop/1` is a no-op — kernel modules are global resources and never
        `rmmod`'d.
        """

        use Application

        @otp_app unquote(otp_app)
        @kernel_modules unquote(kmods)

        @impl Application
        def start(_type, _args) do
          if NBPR.Runtime.on_nerves_target?() do
            Enum.each(@kernel_modules, &NBPR.Runtime.load_kernel_module!(@otp_app, &1))
          end

          Supervisor.start_link([], strategy: :one_for_one, name: __MODULE__)
        end

        @impl Application
        def stop(_state), do: :ok

        @doc """
        Returns the list of kernel modules this Application loads at boot.
        """
        @spec kernel_modules() :: [String.t()]
        def kernel_modules, do: @kernel_modules
      end
    end
  end

  defp build_daemon_moduledoc(%Daemon{} = daemon) do
    """
    Daemon wrapper for `#{daemon.path}`.

    Validates options against the runtime schema, builds argv via
    `#{inspect(elem(daemon.argv_template, 0))}.#{elem(daemon.argv_template, 1)}`,
    and supervises the process under MuonTrap.

    ## Options

    #{NimbleOptions.docs(daemon.opts)}
    """
  end
end

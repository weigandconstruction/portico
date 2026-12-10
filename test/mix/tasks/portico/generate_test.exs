defmodule Mix.Tasks.Portico.GenerateTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  @test_spec_json %{
    "openapi" => "3.0.0",
    "info" => %{
      "title" => "Test API",
      "version" => "1.0.0"
    },
    "paths" => %{
      "/users" => %{
        "get" => %{
          "summary" => "List users",
          "tags" => ["user-management"],
          "parameters" => [
            %{
              "name" => "limit",
              "in" => "query",
              "required" => false,
              "schema" => %{"type" => "integer"}
            }
          ],
          "responses" => %{
            "200" => %{
              "description" => "Success"
            }
          }
        },
        "post" => %{
          "summary" => "Create user",
          "tags" => ["user-management"],
          "requestBody" => %{
            "required" => true,
            "content" => %{
              "application/json" => %{
                "schema" => %{
                  "type" => "object",
                  "properties" => %{
                    "name" => %{"type" => "string"}
                  }
                }
              }
            }
          },
          "responses" => %{
            "201" => %{
              "description" => "Created"
            }
          }
        }
      },
      "/posts/{id}" => %{
        "parameters" => [
          %{
            "name" => "id",
            "in" => "path",
            "required" => true,
            "schema" => %{"type" => "integer"}
          }
        ],
        "get" => %{
          "summary" => "Get post",
          "tags" => ["content"],
          "responses" => %{
            "200" => %{
              "description" => "Success"
            }
          }
        }
      },
      "/untagged" => %{
        "get" => %{
          "summary" => "Untagged endpoint",
          "responses" => %{
            "200" => %{
              "description" => "Success"
            }
          }
        }
      }
    }
  }

  setup do
    # Create a temporary directory for testing
    {:ok, temp_dir} = Briefly.create(type: :directory)

    # Create a test spec file
    spec_file = Path.join(temp_dir, "test_spec.json")
    File.write!(spec_file, Jason.encode!(@test_spec_json))

    %{temp_dir: temp_dir, spec_file: spec_file}
  end

  describe "run/1" do
    test "requires --module argument" do
      assert_raise RuntimeError,
                   "You must provide a name for the API client using --module",
                   fn ->
                     Mix.Tasks.Portico.Generate.run(["--spec", "test.json"])
                   end
    end

    test "rejects a module name that isn't an Elixir alias before reading the spec", %{
      temp_dir: temp_dir
    } do
      invalid = [
        "../../escaped/Poc5",
        "Poc6.X do\nend\nIO.puts(:pwned)\ndefmodule Poc6",
        "my_api",
        "My API",
        "My..API",
        "MyAPI.",
        "Élan",
        ""
      ]

      File.cd!(temp_dir, fn ->
        for module <- invalid do
          message = ~r/--module must be an Elixir module name.*#{Regex.escape(inspect(module))}/s
          args = ["--module", module, "--spec", "missing.json"]
          assert_raise Mix.Error, message, fn -> Mix.Tasks.Portico.Generate.run(args) end
        end

        assert File.ls!() == ["test_spec.json"]
      end)
    end

    test "rejects a config module name that isn't an Elixir alias", %{temp_dir: temp_dir} do
      config_file = Path.join(temp_dir, "config.json")

      for module <- ["../escaped/Evil", nil, 42] do
        File.write!(
          config_file,
          Jason.encode!(%{
            "spec_info" => %{"source" => "missing.json", "module" => module},
            "tags" => []
          })
        )

        message = ~r/spec_info.module in .*config.json must be an Elixir module/

        File.cd!(temp_dir, fn ->
          assert_raise Mix.Error, message, fn ->
            Mix.Tasks.Portico.Generate.run(["--config", config_file])
          end

          refute File.exists?("lib")
        end)
      end
    end

    test "accepts dotted module names", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "MyApp.API_v2", "--spec", spec_file])
        end)

        assert File.read!("lib/my_app/api_v2/client.ex") =~ "defmodule MyApp.API_v2.Client do"
      end)
    end

    test "processes module name correctly", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        # Check that the lib directory was created with the right name
        assert File.exists?("lib/test_api")
        assert File.dir?("lib/test_api")
      end)
    end

    test "creates client module", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        client_file = "lib/test_api/client.ex"
        assert File.exists?(client_file)

        content = File.read!(client_file)
        assert content =~ "defmodule TestAPI.Client"
      end)
    end

    test "records generation details in the client moduledoc only", %{
      temp_dir: temp_dir,
      spec_file: spec_file
    } do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        client = File.read!("lib/test_api/client.ex")
        assert client =~ "  * Spec: #{spec_file}\n"
        assert client =~ "  * Spec version: 1.0.0\n"
        assert client =~ "  * Portico: #{Application.spec(:portico, :vsn)}\n"
        assert client =~ "  * Generated on: #{Date.utc_today()}\n"

        api = File.read!("lib/test_api/api/user_management.ex")
        assert api =~ "See `TestAPI.Client` for generation details."
        refute api =~ "Generated on"
      end)
    end

    test "omits spec version when the spec has none", %{temp_dir: temp_dir} do
      spec = put_in(@test_spec_json, ["info"], %{"title" => "Test API"})
      spec_file = Path.join(temp_dir, "no_version.json")
      File.write!(spec_file, Jason.encode!(spec))

      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        client = File.read!("lib/test_api/client.ex")
        refute client =~ "Spec version"
        assert client =~ "  * Spec: #{spec_file}\n  * Spec SHA-256: "
      end)
    end

    test "creates API modules grouped by tags", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        # Should create user_management module for tagged operations
        user_mgmt_file = "lib/test_api/api/user_management.ex"
        assert File.exists?(user_mgmt_file)

        content = File.read!(user_mgmt_file)
        assert content =~ "defmodule TestAPI.UserManagement"
        assert content =~ "def get_users(client"
        assert content =~ "def post_users(client"

        # Should create content module for content tag
        content_file = "lib/test_api/api/content.ex"
        assert File.exists?(content_file)

        content = File.read!(content_file)
        assert content =~ "defmodule TestAPI.Content"
        assert content =~ "def get_posts_id(client"

        # Should create fallback module for untagged operations
        untagged_file = "lib/test_api/api/untagged.ex"
        assert File.exists?(untagged_file)

        content = File.read!(untagged_file)
        assert content =~ "defmodule TestAPI.Untagged"
        assert content =~ "def get_untagged(client"
      end)
    end

    test "generates correct function signatures", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        user_mgmt_content = File.read!("lib/test_api/api/user_management.ex")

        # GET /users should have optional parameters
        assert user_mgmt_content =~ "def get_users(client, opts \\\\ [])"

        # POST /users should have required body
        assert user_mgmt_content =~ "def post_users(client, body)"

        content_content = File.read!("lib/test_api/api/content.ex")

        # GET /posts/{id} should have required path parameter
        assert content_content =~ "def get_posts_id(client, id)"
      end)
    end

    test "generates correct documentation", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        user_mgmt_content = File.read!("lib/test_api/api/user_management.ex")

        # Note: The summaries are not included in the actual template output
        # The template uses operation.description, not operation.summary
        # This is expected behavior based on the current template

        # Should include parameter documentation
        assert user_mgmt_content =~ "## Parameters"
        assert user_mgmt_content =~ "`limit`"
        assert user_mgmt_content =~ "`body`"
      end)
    end

    test "generates correct HTTP client calls", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        user_mgmt_content = File.read!("lib/test_api/api/user_management.ex")

        # Should include correct HTTP methods and URLs
        assert user_mgmt_content =~ "method: :get"
        assert user_mgmt_content =~ "method: :post"
        assert user_mgmt_content =~ "url: \"/users\""

        # Should include parameter handling
        assert user_mgmt_content =~ "params: ["
        assert user_mgmt_content =~ "json: body"

        content_content = File.read!("lib/test_api/api/content.ex")

        # Should handle path parameters
        assert content_content =~ "url: \"/posts/\#{encode_path(id)}\""
      end)
    end
  end

  describe "--force and --quiet" do
    setup do
      Mix.shell(Mix.Shell.Process)
      on_exit(fn -> Mix.shell(Mix.Shell.IO) end)
    end

    test "regenerating an unchanged spec doesn't prompt", %{
      temp_dir: temp_dir,
      spec_file: spec_file
    } do
      File.cd!(temp_dir, fn ->
        args = ["--module", "TestAPI", "--spec", spec_file]
        Mix.Tasks.Portico.Generate.run(args)
        Mix.Tasks.Portico.Generate.run(args)

        refute_received {:mix_shell, :yes?, _}
      end)
    end

    test "--force overwrites a changed file without asking", %{
      temp_dir: temp_dir,
      spec_file: spec_file
    } do
      File.cd!(temp_dir, fn ->
        args = ["--module", "TestAPI", "--spec", spec_file]
        Mix.Tasks.Portico.Generate.run(args)
        original = File.read!("lib/test_api/client.ex")
        File.write!("lib/test_api/client.ex", "edited")

        Mix.Tasks.Portico.Generate.run(args ++ ["--force"])

        assert File.read!("lib/test_api/client.ex") == original
        refute_received {:mix_shell, :yes?, _}
      end)
    end

    test "--force leaves an unchanged file untouched", %{
      temp_dir: temp_dir,
      spec_file: spec_file
    } do
      File.cd!(temp_dir, fn ->
        args = ["--module", "TestAPI", "--spec", spec_file]
        Mix.Tasks.Portico.Generate.run(args)
        old_mtime = {{2000, 1, 1}, {0, 0, 0}}
        File.touch!("lib/test_api/client.ex", old_mtime)

        Mix.Tasks.Portico.Generate.run(args ++ ["--force"])

        assert File.stat!("lib/test_api/client.ex").mtime == old_mtime
        refute_received {:mix_shell, :yes?, _}
      end)
    end

    test "without --force a changed file prompts", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        args = ["--module", "TestAPI", "--spec", spec_file]
        Mix.Tasks.Portico.Generate.run(args)
        File.write!("lib/test_api/client.ex", "edited")

        send(self(), {:mix_shell_input, :yes?, false})
        Mix.Tasks.Portico.Generate.run(args)

        assert_received {:mix_shell, :yes?, [prompt]}
        assert prompt =~ "client.ex already exists, overwrite?"
        assert File.read!("lib/test_api/client.ex") == "edited"
      end)
    end

    test "--quiet doesn't print each file", %{temp_dir: temp_dir, spec_file: spec_file} do
      File.cd!(temp_dir, fn ->
        Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file, "--quiet"])

        assert File.exists?("lib/test_api/client.ex")
        refute_received {:mix_shell, :info, ["* creating" <> _]}
      end)
    end

    test "are allowed with --config", %{temp_dir: temp_dir, spec_file: spec_file} do
      config_file = Path.join(temp_dir, "config.json")

      File.write!(
        config_file,
        Jason.encode!(%{
          "spec_info" => %{"source" => spec_file, "module" => "TestAPI"},
          "tags" => ["user-management"]
        })
      )

      File.cd!(temp_dir, fn ->
        Mix.Tasks.Portico.Generate.run(["--config", config_file, "--force", "--quiet"])
        assert File.exists?("lib/test_api/api/user_management.ex")
      end)
    end
  end

  describe "tag-based grouping behavior" do
    test "groups operations with same tag into single module", %{temp_dir: temp_dir} do
      spec_with_same_tags = %{
        "openapi" => "3.0.0",
        "info" => %{"title" => "Test", "version" => "1.0"},
        "paths" => %{
          "/users" => %{
            "get" => %{"tags" => ["users"], "summary" => "List users"}
          },
          "/users/{id}" => %{
            "get" => %{"tags" => ["users"], "summary" => "Get user"}
          },
          "/users/{id}/posts" => %{
            "get" => %{"tags" => ["users"], "summary" => "Get user posts"}
          }
        }
      }

      spec_file = Path.join(temp_dir, "same_tags.json")
      File.write!(spec_file, Jason.encode!(spec_with_same_tags))

      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        # Should create only one module for all "users" tagged operations
        users_file = "lib/test_api/api/users.ex"
        assert File.exists?(users_file)

        content = File.read!(users_file)
        assert content =~ "defmodule TestAPI.Users"
        assert content =~ "def get_users(client"
        assert content =~ "def get_users_id(client"
        assert content =~ "def get_users_id_posts(client"

        # Should not create separate modules for each path
        api_dir = "lib/test_api/api"
        api_files = File.ls!(api_dir)
        assert length(api_files) == 1
        assert "users.ex" in api_files
      end)
    end

    test "creates modules for all tags when operation has multiple tags", %{temp_dir: temp_dir} do
      spec_with_multiple_tags = %{
        "openapi" => "3.0.0",
        "info" => %{"title" => "Test", "version" => "1.0"},
        "paths" => %{
          "/multi-tag" => %{
            "get" => %{
              "tags" => ["primary", "secondary", "tertiary"],
              "summary" => "Multi-tag operation"
            }
          }
        }
      }

      spec_file = Path.join(temp_dir, "multi_tags.json")
      File.write!(spec_file, Jason.encode!(spec_with_multiple_tags))

      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        # Should create modules for ALL tags
        primary_file = "lib/test_api/api/primary.ex"
        secondary_file = "lib/test_api/api/secondary.ex"
        tertiary_file = "lib/test_api/api/tertiary.ex"

        assert File.exists?(primary_file)
        assert File.exists?(secondary_file)
        assert File.exists?(tertiary_file)

        # Each module should contain the operation
        primary_content = File.read!(primary_file)
        assert primary_content =~ "defmodule TestAPI.Primary"
        assert primary_content =~ "def get_multi_tag(client"

        secondary_content = File.read!(secondary_file)
        assert secondary_content =~ "defmodule TestAPI.Secondary"
        assert secondary_content =~ "def get_multi_tag(client"

        tertiary_content = File.read!(tertiary_file)
        assert tertiary_content =~ "defmodule TestAPI.Tertiary"
        assert tertiary_content =~ "def get_multi_tag(client"
      end)
    end

    test "handles special characters in tag names", %{temp_dir: temp_dir} do
      spec_with_special_tags = %{
        "openapi" => "3.0.0",
        "info" => %{"title" => "Test", "version" => "1.0"},
        "paths" => %{
          "/special" => %{
            "get" => %{
              "tags" => ["Quality & Safety/punch-list"],
              "summary" => "Special tag operation"
            }
          }
        }
      }

      spec_file = Path.join(temp_dir, "special_tags.json")
      File.write!(spec_file, Jason.encode!(spec_with_special_tags))

      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        # Should create module with sanitized name
        special_file = "lib/test_api/api/quality_safety_punch_list.ex"
        assert File.exists?(special_file)

        content = File.read!(special_file)
        assert content =~ "defmodule TestAPI.QualitySafetyPunchList"
      end)
    end

    test "names tags whose fallback names collide the same however many other tags there are",
         %{temp_dir: temp_dir} do
      # Both hash to the same fallback name, Tagd23a1f51
      colliding = ["!!?!?!??!!?!!?!!", "!?!??!!!??!!!?!!!?"]
      others = for i <- 1..35, do: "tag#{i}"
      spec_file = Path.join(temp_dir, "colliding.json")

      for tags <- [colliding, colliding ++ others] do
        paths =
          tags
          |> Enum.with_index()
          |> Map.new(fn {tag, i} -> {"/p#{i}", %{"get" => %{"tags" => [tag]}}} end)

        File.write!(spec_file, Jason.encode!(%{"openapi" => "3.0.0", "paths" => paths}))

        File.cd!(temp_dir, fn ->
          File.rm_rf!("lib")

          capture_io(fn ->
            Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
          end)

          assert File.read!("lib/test_api/api/tagd23a1f51.ex") =~ "def get_p0(client"
          assert File.read!("lib/test_api/api/tagd23a1f512.ex") =~ "def get_p1(client"
        end)
      end
    end
  end

  describe "fallback behavior" do
    test "falls back to path-based modules when no tags", %{temp_dir: temp_dir} do
      spec_without_tags = %{
        "openapi" => "3.0.0",
        "info" => %{"title" => "Test", "version" => "1.0"},
        "paths" => %{
          "/path1" => %{
            "get" => %{"summary" => "Path 1 operation"}
          },
          "/path2/{id}" => %{
            "post" => %{"summary" => "Path 2 operation"}
          }
        }
      }

      spec_file = Path.join(temp_dir, "no_tags.json")
      File.write!(spec_file, Jason.encode!(spec_without_tags))

      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        # Should create modules based on paths
        path1_file = "lib/test_api/api/path1.ex"
        path2_file = "lib/test_api/api/path2_id.ex"

        assert File.exists?(path1_file)
        assert File.exists?(path2_file)

        path1_content = File.read!(path1_file)
        assert path1_content =~ "defmodule TestAPI.Path1"

        path2_content = File.read!(path2_file)
        assert path2_content =~ "defmodule TestAPI.Path2Id"
      end)
    end

    test "mixes tagged and untagged operations appropriately", %{
      temp_dir: temp_dir,
      spec_file: spec_file
    } do
      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", spec_file])
        end)

        api_dir = "lib/test_api/api"
        api_files = File.ls!(api_dir)

        # Should have modules for both tagged and untagged operations
        # tagged
        assert "user_management.ex" in api_files
        # tagged
        assert "content.ex" in api_files
        # untagged fallback
        assert "untagged.ex" in api_files
      end)
    end
  end

  describe "tag filtering" do
    test "warns about configured tags that aren't in the spec", %{
      temp_dir: temp_dir,
      spec_file: spec_file
    } do
      config_file = Path.join(temp_dir, "config.json")

      File.write!(
        config_file,
        Jason.encode!(%{
          "spec_info" => %{"source" => spec_file, "module" => "TestAPI"},
          "tags" => ["user-management", "Renamed/tag"]
        })
      )

      output =
        capture_io(:stderr, fn ->
          File.cd!(temp_dir, fn ->
            capture_io(fn -> Mix.Tasks.Portico.Generate.run(["--config", config_file]) end)
          end)
        end)

      assert output =~ "These tags aren't in the spec"
      assert output =~ "* Renamed/tag"
      refute output =~ "* user-management"
    end

    test "filters multi-tag operations by any of their tags", %{temp_dir: temp_dir} do
      spec_with_multiple_tags = %{
        "openapi" => "3.0.0",
        "info" => %{"title" => "Test", "version" => "1.0"},
        "paths" => %{
          "/multi-tag-op" => %{
            "get" => %{
              "tags" => ["users", "admin", "reports"],
              "summary" => "Multi-tag operation"
            }
          },
          "/single-tag-op" => %{
            "get" => %{
              "tags" => ["users"],
              "summary" => "Single tag operation"
            }
          },
          "/different-tag-op" => %{
            "get" => %{
              "tags" => ["posts"],
              "summary" => "Different tag operation"
            }
          }
        }
      }

      spec_file = Path.join(temp_dir, "tag_filter_test.json")
      File.write!(spec_file, Jason.encode!(spec_with_multiple_tags))

      File.cd!(temp_dir, fn ->
        # Test filtering by "admin" tag - should get the multi-tag operation
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run([
            "--module",
            "TestAPI",
            "--spec",
            spec_file,
            "--tag",
            "admin"
          ])
        end)

        # Should only create the admin module
        admin_file = "lib/test_api/api/admin.ex"
        assert File.exists?(admin_file)
        refute File.exists?("lib/test_api/api/users.ex")
        refute File.exists?("lib/test_api/api/posts.ex")
        refute File.exists?("lib/test_api/api/reports.ex")

        admin_content = File.read!(admin_file)
        assert admin_content =~ "def get_multi_tag_op(client"
        refute admin_content =~ "def get_single_tag_op(client"
        refute admin_content =~ "def get_different_tag_op(client"

        # Clean up for next test
        File.rm_rf!("lib")

        # Test filtering by "users" tag - should get both operations tagged with "users"
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run([
            "--module",
            "TestAPI",
            "--spec",
            spec_file,
            "--tag",
            "users"
          ])
        end)

        users_file = "lib/test_api/api/users.ex"
        assert File.exists?(users_file)
        refute File.exists?("lib/test_api/api/admin.ex")
        refute File.exists?("lib/test_api/api/posts.ex")
        refute File.exists?("lib/test_api/api/reports.ex")

        users_content = File.read!(users_file)
        assert users_content =~ "def get_multi_tag_op(client"
        assert users_content =~ "def get_single_tag_op(client"
        refute users_content =~ "def get_different_tag_op(client"
      end)
    end

    test "gives a renamed tag the same file with --tag as without", %{temp_dir: temp_dir} do
      paths = %{
        "/a" => %{"get" => %{"tags" => ["Client"]}},
        "/b" => %{"get" => %{"tags" => ["client-api"]}}
      }

      spec_file = Path.join(temp_dir, "client_tag.json")
      File.write!(spec_file, Jason.encode!(%{"openapi" => "3.0.0", "paths" => paths}))
      args = ["--module", "TestAPI", "--spec", spec_file, "--force"]

      File.cd!(temp_dir, fn ->
        capture_io(fn -> Mix.Tasks.Portico.Generate.run(args) end)
        capture_io(fn -> Mix.Tasks.Portico.Generate.run(args ++ ["--tag", "Client"]) end)

        assert File.read!("lib/test_api/api/client_api.ex") =~ "def get_b(client"
        assert File.read!("lib/test_api/api/client_api2.ex") =~ "def get_a(client"
      end)
    end
  end

  describe "config-based generation" do
    test "generates client with default base URL from config", %{temp_dir: temp_dir} do
      # Create a spec with servers
      spec_with_servers =
        Map.put(@test_spec_json, "servers", [
          %{"url" => "https://api.test.com"},
          %{"url" => "https://staging.test.com"}
        ])

      spec_file = Path.join(temp_dir, "spec_with_servers.json")
      File.write!(spec_file, Jason.encode!(spec_with_servers))

      # Generate config
      config_file = Path.join(temp_dir, "test.config.json")

      capture_io(fn ->
        Mix.Tasks.Portico.Config.run(["--spec", spec_file, "--output", config_file])
      end)

      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--config", config_file])
        end)

        client_file = "lib/test_api/client.ex"
        assert File.exists?(client_file)

        content = File.read!(client_file)
        # Should have default base URL
        assert content =~ "@default_base_url \"https://api.test.com\""
        # Should have new/1 function that uses default
        assert content =~ "def new(options \\\\ []) when is_list(options)"
        assert content =~ "|> Keyword.put_new(:base_url, @default_base_url)"
        # Should get application config with dynamic app detection
        assert content =~ "app = Application.get_application(__MODULE__) || :portico"
        assert content =~ "Application.get_env(app, :test_api, [])"
      end)
    end

    test "warns about a config base URL that isn't https, but still uses it", %{
      temp_dir: temp_dir,
      spec_file: spec_file
    } do
      config_file = Path.join(temp_dir, "config.json")

      for {url, warns?} <- [{"http://api.test.com", true}, {"https://api.test.com", false}] do
        File.write!(
          config_file,
          Jason.encode!(%{
            "spec_info" => %{"source" => spec_file, "module" => "TestAPI"},
            "base_url" => url,
            "tags" => ["user-management"]
          })
        )

        stderr =
          capture_io(:stderr, fn ->
            File.cd!(temp_dir, fn ->
              capture_io(fn ->
                Mix.Tasks.Portico.Generate.run(["--config", config_file, "--force"])
              end)
            end)
          end)

        assert stderr =~ "clear text" == warns?
        assert stderr =~ "base_url:" == warns?

        client = File.read!(Path.join(temp_dir, "lib/test_api/client.ex"))
        assert client =~ "@default_base_url #{inspect(url)}"
      end
    end

    test "generates client without default base URL when not in config", %{temp_dir: temp_dir} do
      # Create a spec without servers
      spec_file = Path.join(temp_dir, "spec_no_servers.json")
      File.write!(spec_file, Jason.encode!(@test_spec_json))

      # Generate config
      config_file = Path.join(temp_dir, "test_no_url.config.json")

      capture_io(fn ->
        Mix.Tasks.Portico.Config.run(["--spec", spec_file, "--output", config_file])
      end)

      File.cd!(temp_dir, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--config", config_file])
        end)

        client_file = "lib/test_api/client.ex"
        assert File.exists?(client_file)

        content = File.read!(client_file)
        # Should not have default base URL
        refute content =~ "@default_base_url"
        # Should have new/1 function that requires base_url
        assert content =~ "def new(options) when is_list(options)"
        assert content =~ "base_url is required"
      end)
    end
  end

  describe "error handling" do
    test "handles missing spec file gracefully" do
      assert_raise File.Error, fn ->
        capture_io(fn ->
          Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", "nonexistent.json"])
        end)
      end
    end

    test "handles invalid JSON gracefully", %{temp_dir: temp_dir} do
      invalid_spec = Path.join(temp_dir, "invalid.json")
      File.write!(invalid_spec, "{ invalid json }")

      File.cd!(temp_dir, fn ->
        assert_raise Jason.DecodeError, fn ->
          capture_io(fn ->
            Mix.Tasks.Portico.Generate.run(["--module", "TestAPI", "--spec", invalid_spec])
          end)
        end
      end)
    end
  end
end

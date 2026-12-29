defmodule NervesHubWeb.API.DeviceUpdateAttemptControllerTest do
  use NervesHubWeb.APIConnCase, async: true

  alias NervesHub.Devices
  alias NervesHub.Fixtures

  setup %{org: org, product: product, user: user, tmp_dir: tmp_dir} do
    org_key = Fixtures.org_key_fixture(org, user, tmp_dir)
    source = Fixtures.firmware_fixture(org_key, product, %{dir: tmp_dir})
    target = Fixtures.firmware_fixture(org_key, product, %{dir: tmp_dir})
    {:ok, device} = Devices.create_device(product, %{identifier: "device-1234"})
    {:ok, other} = Devices.create_device(product, %{identifier: "device-5678"})

    [device: device, other: other, source: source, target: target, now: DateTime.utc_now()]
  end

  defp path(conn, org, product, device, params \\ []) do
    Routes.api_device_update_attempt_path(conn, :index, org.name, product.name, device.identifier, params)
  end

  defp attempt(device, status, at, firmwares, opts \\ []) do
    Fixtures.update_attempt(
      device,
      status,
      [ended_at: at, source_firmware_uuid: firmwares.source.uuid, firmware: firmwares.target] ++ opts
    )
  end

  defp statuses(response), do: Enum.map(response["data"], & &1["status"])

  describe "index" do
    test "is empty for a device that never updated", %{conn: conn, org: org, product: product, device: device} do
      assert json_response(get(conn, path(conn, org, product, device)), 200) == %{"data" => []}
    end

    test "returns attempts newest first, with the firmware versions", %{
      conn: conn,
      org: org,
      product: product,
      device: device,
      source: source,
      target: target,
      now: now
    } do
      firmwares = %{source: source, target: target}
      attempt(device, :failed, DateTime.add(now, -120), firmwares, reason: "fwup: signature check failed")
      attempt(device, :succeeded, DateTime.add(now, -60), firmwares)

      response = json_response(get(conn, path(conn, org, product, device)), 200)

      assert statuses(response) == ["succeeded", "failed"]

      assert [
               %{"reason" => nil},
               %{
                 "reason" => "fwup: signature check failed",
                 "source" => %{"uuid" => source_uuid, "version" => source_version},
                 "target" => %{"uuid" => target_uuid},
                 "deployment_group" => nil
               }
             ] = response["data"]

      assert {source_uuid, source_version, target_uuid} == {source.uuid, source.version, target.uuid}
    end

    test "does not return another device's attempts", %{
      conn: conn,
      org: org,
      product: product,
      device: device,
      other: other,
      source: source,
      target: target,
      now: now
    } do
      attempt(other, :failed, now, %{source: source, target: target})

      assert json_response(get(conn, path(conn, org, product, device)), 200) == %{"data" => []}
    end

    test "is reachable on the short device URL", %{conn: conn, device: device, source: source, target: target, now: now} do
      attempt(device, :succeeded, now, %{source: source, target: target})

      conn = get(conn, Routes.api_device_update_attempt_path(conn, :index, device.identifier))

      assert statuses(json_response(conn, 200)) == ["succeeded"]
    end

    test "is refused for a user outside the organization", %{conn2: conn2, org: org, product: product, device: device} do
      assert_error_sent(404, fn -> get(conn2, path(conn2, org, product, device)) end)
      |> assert_authorization_error(404)
    end
  end

  describe "index, filtered" do
    setup %{device: device, source: source, target: target, now: now} do
      firmwares = %{source: source, target: target}
      attempt(device, :failed, DateTime.add(now, -300), firmwares)
      attempt(device, :rescheduled, DateTime.add(now, -200), firmwares)
      attempt(device, :succeeded, DateTime.add(now, -100), firmwares)
      :ok
    end

    test "by status, comma separated", %{conn: conn, org: org, product: product, device: device} do
      conn = get(conn, path(conn, org, product, device, status: "failed,succeeded", order: "asc"))

      assert statuses(json_response(conn, 200)) == ["failed", "succeeded"]
    end

    test "by a window of time, which pages with before", %{
      conn: conn,
      org: org,
      product: product,
      device: device,
      now: now
    } do
      params = [since: DateTime.to_iso8601(DateTime.add(now, -250)), limit: 1]
      page = json_response(get(conn, path(conn, org, product, device, params)), 200)
      assert statuses(page) == ["succeeded"]

      [%{"timestamp" => oldest}] = page["data"]
      next = json_response(get(conn, path(conn, org, product, device, params ++ [before: oldest])), 200)
      assert statuses(next) == ["rescheduled"]
    end

    test "refuses a limit out of range", %{conn: conn, org: org, product: product, device: device} do
      conn = get(conn, path(conn, org, product, device, limit: "0"))

      assert json_response(conn, 422)["errors"]["detail"] =~ "limit must be a whole number between 1 and 1000"
    end
  end
end

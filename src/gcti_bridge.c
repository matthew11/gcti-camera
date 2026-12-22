// SPDX-License-Identifier: GPL-2.0
/*
 * Board-specific Intel IPU6 sensor fwnode bridge for the CHUWI Hi10 Max.
 *
 * The in-tree ipu-bridge does not know the GCTI5035/GCTI8034 ACPI HIDs.
 * Instead of replacing the whole in-tree ipu-bridge module (which is
 * kernel-version dependent), this module creates the same kind of
 * software-node graph for the active board sensors, gated to the known DMI
 * platform.
 *
 * It must be loaded before intel-ipu6 (and gc5035/gc8034) probes; the package
 * installs modprobe softdeps for that.  If loaded after intel-ipu6 has
 * already probed the PCI device, it refuses with -EBUSY (a reboot is needed).
 */

#include <linux/acpi.h>
#include <acpi/acpi_bus.h>
#include <linux/device.h>
#include <linux/dmi.h>
#include <linux/fwnode.h>
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/property.h>
#include <linux/slab.h>
#include <linux/string.h>

#include <media/ipu-bridge.h>
#include <media/ipu6-pci-table.h>
#include <media/v4l2-fwnode.h>

MODULE_IMPORT_NS("INTEL_IPU_BRIDGE");

#define GCTI_MAX_SENSORS		4
#define GCTI_MAX_SSDB_LINK		8

struct gcti_sensor_config {
	const char *hid;
	u8 nr_link_freqs;
	u64 link_freqs[MAX_NUM_LINK_FREQS];
};

/*
 * Sensors handled on the supported platform(s).
 */
static const struct gcti_sensor_config gcti_supported_sensors[] = {
	{
		.hid = "GCTI5035",
		.nr_link_freqs = 1,
		.link_freqs = { 438000000 },
	},
	{
		.hid = "GCTI8034",
		.nr_link_freqs = 1,
		/* 19.2 MHz MCLK * 14 = 268.8 MHz */
		.link_freqs = { 268800000 },
	},
};

static const struct ipu_property_names gcti_prop_names = {
	.clock_frequency = "clock-frequency",
	.rotation = "rotation",
	.orientation = "orientation",
	.bus_type = "bus-type",
	.data_lanes = "data-lanes",
	.remote_endpoint = "remote-endpoint",
	.link_frequencies = "link-frequencies",
};

static const struct dmi_system_id gcti_bridge_dmi_table[] __initconst = {
	{
		.matches = {
			DMI_MATCH(DMI_SYS_VENDOR, "CHUWI"),
			DMI_MATCH(DMI_PRODUCT_NAME, "Hi10 Max"),
		},
	},
	{ }
};

struct gcti_bridge_state {
	char ipu_node_name[ACPI_ID_LEN];
	struct software_node ipu_hid_node;
	u32 data_lanes[IPU_MAX_LANES];
	struct ipu_sensor sensors[GCTI_MAX_SENSORS];
	struct acpi_device *sensor_adevs[GCTI_MAX_SENSORS];
	struct pci_dev *ipu_pdev;
	unsigned int n_sensors;
	bool attached;
};

static struct gcti_bridge_state gcti;

static bool force;
module_param(force, bool, 0444);
MODULE_PARM_DESC(force, "Attach the GCTI sensor IPU6 fwnode graph on unsupported DMI systems");

static void gcti_init_swnode_names(struct ipu_sensor *sensor)
{
	snprintf(sensor->node_names.remote_port,
		 sizeof(sensor->node_names.remote_port),
		 SWNODE_GRAPH_PORT_NAME_FMT, sensor->link);
	snprintf(sensor->node_names.port,
		 sizeof(sensor->node_names.port),
		 SWNODE_GRAPH_PORT_NAME_FMT, 0);
	snprintf(sensor->node_names.endpoint,
		 sizeof(sensor->node_names.endpoint),
		 SWNODE_GRAPH_ENDPOINT_NAME_FMT, 0);
}

static void gcti_init_swnode_group(struct ipu_sensor *sensor)
{
	struct software_node *nodes = sensor->swnodes;

	sensor->group[SWNODE_SENSOR_HID] = &nodes[SWNODE_SENSOR_HID];
	sensor->group[SWNODE_SENSOR_PORT] = &nodes[SWNODE_SENSOR_PORT];
	sensor->group[SWNODE_SENSOR_ENDPOINT] = &nodes[SWNODE_SENSOR_ENDPOINT];
	sensor->group[SWNODE_IPU_PORT] = &nodes[SWNODE_IPU_PORT];
	sensor->group[SWNODE_IPU_ENDPOINT] = &nodes[SWNODE_IPU_ENDPOINT];
}

static void gcti_create_fwnode_properties(struct ipu_sensor *sensor,
					  struct gcti_bridge_state *st,
					  const struct gcti_sensor_config *cfg)
{
	struct ipu_property_names *names = &sensor->prop_names;
	struct software_node *nodes = sensor->swnodes;

	sensor->prop_names = gcti_prop_names;

	sensor->local_ref[0] =
		SOFTWARE_NODE_REFERENCE(&nodes[SWNODE_IPU_ENDPOINT]);
	sensor->remote_ref[0] =
		SOFTWARE_NODE_REFERENCE(&nodes[SWNODE_SENSOR_ENDPOINT]);

	sensor->dev_properties[0] = PROPERTY_ENTRY_U32(
		names->clock_frequency, sensor->mclkspeed);
	sensor->dev_properties[1] = PROPERTY_ENTRY_U32(
		names->rotation, sensor->rotation);
	sensor->dev_properties[2] = PROPERTY_ENTRY_U32(
		names->orientation, sensor->orientation);

	sensor->ep_properties[0] = PROPERTY_ENTRY_U32(
		names->bus_type, V4L2_FWNODE_BUS_TYPE_CSI2_DPHY);
	sensor->ep_properties[1] = PROPERTY_ENTRY_U32_ARRAY_LEN(
		names->data_lanes, st->data_lanes, sensor->lanes);
	sensor->ep_properties[2] = PROPERTY_ENTRY_REF_ARRAY(
		names->remote_endpoint, sensor->local_ref);

	if (cfg->nr_link_freqs > 0)
		sensor->ep_properties[3] = PROPERTY_ENTRY_U64_ARRAY_LEN(
			names->link_frequencies, cfg->link_freqs,
			cfg->nr_link_freqs);

	sensor->ipu_properties[0] = PROPERTY_ENTRY_U32_ARRAY_LEN(
		names->data_lanes, st->data_lanes, sensor->lanes);
	sensor->ipu_properties[1] = PROPERTY_ENTRY_REF_ARRAY(
		names->remote_endpoint, sensor->remote_ref);
}

static void gcti_create_connection_swnodes(struct ipu_sensor *sensor,
					   struct gcti_bridge_state *st)
{
	struct software_node *nodes = sensor->swnodes;

	gcti_init_swnode_names(sensor);

	nodes[SWNODE_SENSOR_HID] = NODE_SENSOR(sensor->name,
					       sensor->dev_properties);
	nodes[SWNODE_SENSOR_PORT] = NODE_PORT(sensor->node_names.port,
					      &nodes[SWNODE_SENSOR_HID]);
	nodes[SWNODE_SENSOR_ENDPOINT] = NODE_ENDPOINT(
		sensor->node_names.endpoint,
		&nodes[SWNODE_SENSOR_PORT],
		sensor->ep_properties);
	nodes[SWNODE_IPU_PORT] = NODE_PORT(sensor->node_names.remote_port,
					   &st->ipu_hid_node);
	nodes[SWNODE_IPU_ENDPOINT] = NODE_ENDPOINT(
		sensor->node_names.endpoint,
		&nodes[SWNODE_IPU_PORT],
		sensor->ipu_properties);

	gcti_init_swnode_group(sensor);
}

static bool gcti_fwnode_has_graph(struct fwnode_handle *fwnode)
{
	struct fwnode_handle *endpoint;

	if (IS_ERR_OR_NULL(fwnode))
		return false;

	endpoint = fwnode_graph_get_next_endpoint(fwnode, NULL);
	if (endpoint) {
		fwnode_handle_put(endpoint);
		return true;
	}

	return gcti_fwnode_has_graph(fwnode->secondary);
}

static struct pci_dev *gcti_find_ipu6(void)
{
	unsigned int i;

	for (i = 0; ipu6_pci_tbl[i].vendor; i++) {
		struct pci_dev *pdev;

		pdev = pci_get_device(ipu6_pci_tbl[i].vendor,
				      ipu6_pci_tbl[i].device, NULL);
		if (pdev)
			return pdev;
	}

	return NULL;
}

static struct acpi_device *gcti_find_active_sensor(const char *hid)
{
	struct acpi_device *adev;

	adev = acpi_dev_get_first_match_dev(hid, NULL, -1);
	if (!adev)
		return NULL;

	if (!ACPI_PTR(adev->status.enabled)) {
		acpi_dev_put(adev);
		return NULL;
	}

	return adev;
}

static int gcti_bridge_init_device(struct gcti_bridge_state *st)
{
	unsigned int i, n = 0;
	int ret;

	memset(st, 0, sizeof(*st));
	for (i = 0; i < IPU_MAX_LANES; i++)
		st->data_lanes[i] = i + 1;

	strscpy(st->ipu_node_name, IPU_HID, sizeof(st->ipu_node_name));
	st->ipu_hid_node.name = st->ipu_node_name;

	st->ipu_pdev = gcti_find_ipu6();
	if (!st->ipu_pdev) {
		pr_err("Intel IPU6 PCI device not found\n");
		return -ENODEV;
	}

	if (device_is_bound(&st->ipu_pdev->dev)) {
		pr_err("intel-ipu6 is already bound; load gcti_bridge before intel-ipu6 (reboot required)\n");
		ret = -EBUSY;
		goto err_put_pdev;
	}

	if (gcti_fwnode_has_graph(dev_fwnode(&st->ipu_pdev->dev))) {
		pr_err("IPU6 device already has a fwnode graph; refusing to preempt it\n");
		ret = -EBUSY;
		goto err_put_pdev;
	}

	ret = software_node_register(&st->ipu_hid_node);
	if (ret) {
		pr_err("failed to register IPU6 root software node: %d\n", ret);
		goto err_put_pdev;
	}

	for (i = 0; i < ARRAY_SIZE(gcti_supported_sensors); i++) {
		const struct gcti_sensor_config *cfg = &gcti_supported_sensors[i];
		struct ipu_sensor *sensor;
		struct acpi_device *adev;

		if (n >= GCTI_MAX_SENSORS)
			break;

		adev = gcti_find_active_sensor(cfg->hid);
		if (!adev)
			continue;

		sensor = &st->sensors[n];
		ret = ipu_bridge_parse_ssdb(adev, sensor);
		if (ret) {
			pr_err("failed to parse SSDB for %s: %d\n",
			       acpi_dev_name(adev), ret);
			acpi_dev_put(adev);
			goto err_unregister_groups;
		}

		if (!sensor->lanes || sensor->lanes > IPU_MAX_LANES ||
		    sensor->link >= GCTI_MAX_SSDB_LINK) {
			pr_err("invalid SSDB topology for %s: link=%u lanes=%u\n",
			       acpi_dev_name(adev), sensor->link,
			       sensor->lanes);
			acpi_dev_put(adev);
			ret = -EINVAL;
			goto err_unregister_groups;
		}

		/* No VCM support in this board shim. */
		sensor->vcm_type = NULL;
		snprintf(sensor->name, sizeof(sensor->name), "%s-%u",
			 cfg->hid, sensor->link);
		sensor->adev = adev;

		gcti_create_fwnode_properties(sensor, st, cfg);
		gcti_create_connection_swnodes(sensor, st);

		ret = software_node_register_node_group(sensor->group);
		if (ret) {
			pr_err("failed to register software nodes for %s: %d\n",
			       acpi_dev_name(adev), ret);
			acpi_dev_put(adev);
			goto err_unregister_groups;
		}

		st->sensor_adevs[n] = adev;
		n++;
	}

	if (!n) {
		pr_err("no supported active camera sensor found\n");
		ret = -ENODEV;
		goto err_unregister_groups;
	}

	st->n_sensors = n;

	/* Attach the sensor side fwnodes. */
	for (i = 0; i < st->n_sensors; i++) {
		struct ipu_sensor *sensor = &st->sensors[i];
		struct fwnode_handle *sensor_fwnode;
		struct fwnode_handle *primary;

		sensor_fwnode = software_node_fwnode(
			&sensor->swnodes[SWNODE_SENSOR_HID]);
		if (!sensor_fwnode) {
			ret = -ENODEV;
			goto err_detach_sensor_fwnodes;
		}

		primary = acpi_fwnode_handle(sensor->adev);
		if (!primary || primary->secondary) {
			pr_err("%s already has a secondary fwnode\n",
			       acpi_dev_name(sensor->adev));
			ret = -EBUSY;
			goto err_detach_sensor_fwnodes;
		}

		primary->secondary = sensor_fwnode;
	}

	{
		struct fwnode_handle *ipu_fwnode =
			software_node_fwnode(&st->ipu_hid_node);

		if (!ipu_fwnode) {
			ret = -ENODEV;
			goto err_detach_sensor_fwnodes;
		}

		set_secondary_fwnode(&st->ipu_pdev->dev, ipu_fwnode);
	}

	st->attached = true;

	for (i = 0; i < st->n_sensors; i++) {
		struct ipu_sensor *sensor = &st->sensors[i];

		pr_info("attached %s (link=%u lanes=%u mclk=%u rotation=%u orientation=%u)\n",
			acpi_dev_name(sensor->adev), sensor->link,
			sensor->lanes, sensor->mclkspeed,
			sensor->rotation, sensor->orientation);
	}

	/*
	 * The registered fwnode graph stays referenced by the sensor/PCI
	 * devices.  Pin the module so it cannot be unloaded under them; an
	 * uninstall of this shim requires removing it and rebooting.
	 */
	__module_get(THIS_MODULE);

	return 0;

err_detach_sensor_fwnodes:
	for (i = 0; i < st->n_sensors; i++) {
		struct ipu_sensor *sensor = &st->sensors[i];
		struct fwnode_handle *primary =
			acpi_fwnode_handle(st->sensor_adevs[i]);
		struct fwnode_handle *sensor_fwnode =
			software_node_fwnode(&sensor->swnodes[SWNODE_SENSOR_HID]);

		if (primary && primary->secondary == sensor_fwnode)
			primary->secondary = NULL;
	}
err_unregister_groups:
	for (i = 0; i < n; i++) {
		software_node_unregister_node_group(st->sensors[i].group);
		acpi_dev_put(st->sensor_adevs[i]);
		st->sensor_adevs[i] = NULL;
	}
	software_node_unregister(&st->ipu_hid_node);
	st->n_sensors = 0;
err_put_pdev:
	pci_dev_put(st->ipu_pdev);
	st->ipu_pdev = NULL;
	return ret;
}

static int __init gcti_bridge_init(void)
{
	if (!dmi_check_system(gcti_bridge_dmi_table) && !force) {
		pr_info("unsupported platform, skipping (set force=1 to override)\n");
		return 0;
	}

	pr_info("registering GCTI sensor fwnode graph\n");
	return gcti_bridge_init_device(&gcti);
}

static void __exit gcti_bridge_exit(void)
{
	/* Module is pinned while the graph is referenced; unload not expected. */
}

module_init(gcti_bridge_init);
module_exit(gcti_bridge_exit);

MODULE_AUTHOR("gcti-camera contributors");
MODULE_DESCRIPTION("Board-specific Intel IPU6 fwnode graph bridge for GCTI5035/GCTI8034");
MODULE_LICENSE("GPL");

/*
 * Read-only host CPU temperature bridge for the AMD sensor profile.
 *
 * The device scans the host's k10temp (or zenpower) hwmon channels and exposes
 * the preferred Tdie/Tctl reading through a small ISA I/O port.  The matching
 * SSDT reads that port from TZ00._TMP.  A missing reading is reported as
 * UINT32_MAX so the guest can fall back to a fixed temperature instead of
 * receiving an invalid ACPI value.
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qemu/error-report.h"
#include "qemu/module.h"
#include "hw/isa/isa.h"
#include "hw/core/qdev-properties.h"

#define TYPE_HOST_SENSORS "host-sensors"
OBJECT_DECLARE_SIMPLE_TYPE(HostSensorsState, HOST_SENSORS)

#define HOST_SENSORS_IO_SIZE     0x10
#define HOST_SENSORS_REG_TEMP    0x00
#define HOST_SENSORS_REG_STATUS  0x04
#define HOST_SENSORS_INVALID     UINT32_MAX

struct HostSensorsState {
    ISADevice parent_obj;

    MemoryRegion io;
    uint32_t ioport;
    char *temp_path;
};

static char *host_sensors_read_text(const char *path)
{
    g_autofree char *contents = NULL;

    if (!g_file_get_contents(path, &contents, NULL, NULL)) {
        return NULL;
    }
    return g_strdup(g_strstrip(contents));
}

static char *host_sensors_find_channel(const char *hwmon_dir)
{
    g_autoptr(GDir) dir = NULL;
    const char *entry;
    char *tdie = NULL;
    char *tctl = NULL;
    char *first = NULL;

    dir = g_dir_open(hwmon_dir, 0, NULL);
    if (!dir) {
        return NULL;
    }

    while ((entry = g_dir_read_name(dir)) != NULL) {
        g_autofree char *input = NULL;
        g_autofree char *label_path = NULL;
        g_autofree char *label = NULL;
        g_autofree char *base = NULL;

        if (!g_str_has_prefix(entry, "temp") ||
            !g_str_has_suffix(entry, "_input")) {
            continue;
        }

        input = g_build_filename(hwmon_dir, entry, NULL);
        base = g_strndup(entry, strlen(entry) - strlen("_input"));
        label_path = g_strdup_printf("%s/%s_label", hwmon_dir, base);
        label = host_sensors_read_text(label_path);

        if (label && g_str_equal(label, "Tdie")) {
            g_free(tdie);
            tdie = g_strdup(input);
        } else if (label && g_str_equal(label, "Tctl")) {
            g_free(tctl);
            tctl = g_strdup(input);
        } else if (!first) {
            first = g_strdup(input);
        }
    }

    if (tdie) {
        g_free(tctl);
        g_free(first);
        return tdie;
    }
    if (tctl) {
        g_free(first);
        return tctl;
    }
    return first ? first : NULL;
}

static char *host_sensors_find_k10temp(void)
{
    g_autoptr(GDir) dir = NULL;
    const char *entry;
    char *zenpower = NULL;

    dir = g_dir_open("/sys/class/hwmon", 0, NULL);
    if (!dir) {
        return NULL;
    }

    while ((entry = g_dir_read_name(dir)) != NULL) {
        g_autofree char *hwmon_dir = NULL;
        g_autofree char *name_path = NULL;
        g_autofree char *name = NULL;
        char *channel;

        hwmon_dir = g_build_filename("/sys/class/hwmon", entry, NULL);
        name_path = g_build_filename(hwmon_dir, "name", NULL);
        name = host_sensors_read_text(name_path);
        if (!name) {
            continue;
        }

        if (g_str_equal(name, "k10temp")) {
            channel = host_sensors_find_channel(hwmon_dir);
            if (channel) {
                g_free(zenpower);
                return channel;
            }
        } else if (g_str_equal(name, "zenpower") && !zenpower) {
            zenpower = host_sensors_find_channel(hwmon_dir);
        }
    }

    return zenpower;
}

static uint32_t host_sensors_read_millidegrees(HostSensorsState *s)
{
    g_autofree char *contents = NULL;
    char *end = NULL;
    gint64 value;

    if (!s->temp_path ||
        !g_file_get_contents(s->temp_path, &contents, NULL, NULL)) {
        return HOST_SENSORS_INVALID;
    }

    errno = 0;
    value = g_ascii_strtoll(g_strstrip(contents), &end, 10);
    if (errno || end == contents || value < 0 || value > 150000) {
        return HOST_SENSORS_INVALID;
    }
    return value;
}

static uint64_t host_sensors_io_read(void *opaque, hwaddr offset,
                                     unsigned size)
{
    HostSensorsState *s = HOST_SENSORS(opaque);
    uint32_t temperature;

    if (offset & 3 || size != 4) {
        return UINT64_MAX;
    }

    switch (offset) {
    case HOST_SENSORS_REG_TEMP:
        return host_sensors_read_millidegrees(s);
    case HOST_SENSORS_REG_STATUS:
        temperature = host_sensors_read_millidegrees(s);
        return temperature == HOST_SENSORS_INVALID ? 0 : 1;
    default:
        return HOST_SENSORS_INVALID;
    }
}

static void host_sensors_io_write(void *opaque, hwaddr offset,
                                  uint64_t value, unsigned size)
{
    /* Read-only by design. */
}

static const MemoryRegionOps host_sensors_io_ops = {
    .read = host_sensors_io_read,
    .write = host_sensors_io_write,
    .valid = {
        .min_access_size = 4,
        .max_access_size = 4,
        .unaligned = false,
    },
    .impl = {
        .min_access_size = 4,
        .max_access_size = 4,
    },
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static void host_sensors_realize(DeviceState *dev, Error **errp)
{
    HostSensorsState *s = HOST_SENSORS(dev);

    if (!s->temp_path) {
        s->temp_path = host_sensors_find_k10temp();
    }
    if (!s->temp_path) {
        warn_report("host-sensors: k10temp/zenpower temperature channel not "
                    "found; guest will keep the SSDT fallback temperature");
    }

    memory_region_init_io(&s->io, OBJECT(s), &host_sensors_io_ops, s,
                          TYPE_HOST_SENSORS, HOST_SENSORS_IO_SIZE);
    isa_register_ioport(ISA_DEVICE(dev), &s->io, s->ioport);
}

static void host_sensors_unrealize(DeviceState *dev)
{
    HostSensorsState *s = HOST_SENSORS(dev);

    g_free(s->temp_path);
    s->temp_path = NULL;
}

static const Property host_sensors_properties[] = {
    DEFINE_PROP_UINT32("ioport", HostSensorsState, ioport, 0x0a20),
    DEFINE_PROP_STRING("temp-path", HostSensorsState, temp_path),
};

static void host_sensors_class_init(ObjectClass *oc, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(oc);

    dc->realize = host_sensors_realize;
    dc->unrealize = host_sensors_unrealize;
    dc->desc = "Read-only host k10temp temperature bridge";
    device_class_set_props(dc, host_sensors_properties);
}

static const TypeInfo host_sensors_info = {
    .name = TYPE_HOST_SENSORS,
    .parent = TYPE_ISA_DEVICE,
    .instance_size = sizeof(HostSensorsState),
    .class_init = host_sensors_class_init,
};

static void host_sensors_register_types(void)
{
    type_register_static(&host_sensors_info);
}

type_init(host_sensors_register_types)

/**
 * vim: set ts=4 :
 * =============================================================================
 * Source Micspam SourceMod Extension
 * =============================================================================
 */

#ifndef _INCLUDE_SOURCE_MICSPAM_EXTENSION_CONFIG_H_
#define _INCLUDE_SOURCE_MICSPAM_EXTENSION_CONFIG_H_

/** Basic information exposed publicly. */
#define SMEXT_CONF_NAME        "Source Micspam"
#define SMEXT_CONF_DESCRIPTION "Whale Concert SourceTV audio bridge"
#define SMEXT_CONF_VERSION     "1.2.0"
#define SMEXT_CONF_AUTHOR      "Kogasatopia"
#define SMEXT_CONF_URL         "https://www.sourcemod.net/"
#define SMEXT_CONF_LOGTAG      "SOURCEMIC"
#define SMEXT_CONF_LICENSE     "GPL"
#define SMEXT_CONF_DATESTRING  __DATE__

/** Exposes extension's main interface. */
#define SMEXT_LINK(name) SDKExtension *g_pExtensionIface = name;

#define SMEXT_CONF_METAMOD


#endif // _INCLUDE_SOURCE_MICSPAM_EXTENSION_CONFIG_H_

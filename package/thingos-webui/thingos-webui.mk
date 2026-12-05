################################################################################
#
# thingos-webui
#
################################################################################

# Kept in this repository (from avanc/thingos-webui fe283ae), so photOS
# settings can be added to the web UI together with the slideshow code.
THINGOS_WEBUI_VERSION = local
THINGOS_WEBUI_SITE = $(THINGOS_WEBUI_PKGDIR)/src
THINGOS_WEBUI_SITE_METHOD = local

THINGOS_WEBUI_LICENSE = GPL-2.0
THINGOS_WEBUI_SETUP_TYPE = setuptools

define THINGOS_WEBUI_INSTALL_TARGET_CMDS
    # setuptools install
    (cd $($(PKG)_BUILDDIR)/; \
        $($(PKG)_BASE_ENV) $($(PKG)_ENV) \
        $($(PKG)_PYTHON_INTERPRETER) setup.py install \
        $($(PKG)_BASE_INSTALL_TARGET_OPTS) \
        $($(PKG)_INSTALL_TARGET_OPTS))

	$(INSTALL) -D -m 0755 $(THINGOS_WEBUI_PKGDIR)/S81webui $(TARGET_DIR)/etc/init.d/S81webui
endef

$(eval $(python-package))

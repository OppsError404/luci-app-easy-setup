include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-easy-setup
PKG_VERSION:=2.0.1
PKG_RELEASE:=3
PKG_LICENSE:=MIT
PKG_MAINTAINER:=Mahid
PKG_URL:=https://github.com/OppsError404/luci-app-easy-setup

include $(INCLUDE_DIR)/package.mk

define Package/luci-app-easy-setup
  SECTION:=luci
  CATEGORY:=LuCI
  TITLE:=Easy Setup LuCI Page
  DEPENDS:=+luci-base +rpcd-mod-iwinfo +ip-bridge
  PKGARCH:=all
endef

define Package/luci-app-easy-setup/description
  Easy Setup wizard for LuCI to configure WAN, Wi-Fi, and guest networks from a single page.
endef

LUCI_TMPL_DIR:=/usr/share/ucode/luci/template/easy_setup
PKG_STORE:=/usr/share/ucode/easy_setup
RPCD_UCODE_DIR:=/usr/share/rpcd/ucode
ES_VIEW_RES:=/www/luci-static/resources/view/easy_setup
LUCI_MENU_DIR:=/usr/share/luci/menu.d
RPCD_ACL_DIR:=/usr/share/rpcd/acl.d

define Build/Configure
endef

define Build/Compile
	# Use gzip -n for reproducible assets; init unpacks them into RAM.
	find $(PKG_BUILD_DIR)$(ES_VIEW_RES) \
		-type f ! -name '*.gz' -exec gzip -9n -kf {} +
endef

define Package/luci-app-easy-setup/install
	$(INSTALL_DIR) $(1)$(LUCI_TMPL_DIR) $(1)$(PKG_STORE) \
		$(1)$(RPCD_UCODE_DIR) $(1)$(ES_VIEW_RES) \
		$(1)$(LUCI_MENU_DIR) $(1)$(RPCD_ACL_DIR) $(1)/etc/init.d $(1)/usr/libexec

	$(INSTALL_DATA) $(PKG_BUILD_DIR)$(LUCI_TMPL_DIR)/*.ut $(1)$(LUCI_TMPL_DIR)/
	$(INSTALL_DATA) $(PKG_BUILD_DIR)$(PKG_STORE)/*.uc $(1)$(PKG_STORE)/

	# Ship only the compressed assets.
	$(INSTALL_DATA) $(PKG_BUILD_DIR)$(ES_VIEW_RES)/*.gz $(1)$(ES_VIEW_RES)/

	# Menu registration and ACL
	$(INSTALL_DATA) $(PKG_BUILD_DIR)$(LUCI_MENU_DIR)/luci-app-easy-setup.json \
		$(1)$(LUCI_MENU_DIR)/
	$(INSTALL_DATA) $(PKG_BUILD_DIR)$(RPCD_ACL_DIR)/luci-app-easy-setup.json \
		$(1)$(RPCD_ACL_DIR)/

	# Native rpcd ubus registration; business logic runs in an isolated worker.
	$(INSTALL_DATA) $(PKG_BUILD_DIR)$(RPCD_UCODE_DIR)/easy_setup.uc $(1)$(RPCD_UCODE_DIR)/

	# Native service owner (assets, capability cache, reload); init.d is glue.
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/usr/libexec/easy-setup-service.uc \
		$(1)/usr/libexec/easy-setup-service.uc

	# One-time upgrade owner; also embedded in preinst and the APK pre-upgrade.
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/usr/libexec/easy-setup-migrate.uc \
		$(1)/usr/libexec/easy-setup-migrate.uc

	$(INSTALL_BIN) $(PKG_BUILD_DIR)/etc/init.d/easy_setup \
		$(1)/etc/init.d/
endef

define Package/luci-app-easy-setup/preinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$${IPKG_NO_SCRIPT}" = "1" ] && exit 0

# Snapshot the Lua-era entrypoints before the package files are replaced.
# Embedded so this works even before the new migrate script is unpacked; APK
# does not abort file replacement when this hook fails, so it must succeed.
# Output is suppressed on success: apk/opkg echo every line a hook prints, and
# users see it as noise during a normal install. A failure is reported once, in
# plain language, on stderr.
if ! /usr/bin/ucode -S - pre '$(VERSION)' >/dev/null 2>/tmp/easy-setup-pre.log <<'EASY_SETUP_MIGRATION_UCODE'
$(file <$(CURDIR)/src/usr/libexec/easy-setup-migrate.uc)
EASY_SETUP_MIGRATION_UCODE
then
	printf '%s\n' 'Easy Setup: could not prepare the upgrade; keeping the current runtime' >&2
	rm -f /tmp/easy-setup-pre.log
	# APK does not abort file replacement on a failed pre-install hook, so this
	# must not fail the install. The migration stays fail-closed and the package
	# answers "migration in progress" instead of mixing runtimes.
	exit 0
fi
rm -f /tmp/easy-setup-pre.log
exit 0
endef

define Package/luci-app-easy-setup/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0

rm -f /tmp/luci-indexcache /tmp/luci-modulecache /tmp/luci-*cache* 2>/dev/null || true

if [ -f /etc/init.d/easy_setup.apk-new ]; then
	mv /etc/init.d/easy_setup.apk-new /etc/init.d/easy_setup
fi
if [ -f /etc/init.d/easy_setup.opkg-new ]; then
	mv /etc/init.d/easy_setup.opkg-new /etc/init.d/easy_setup
fi

# Retire the Lua-era files and unblock the runtime only once the native payload
# is verified. A failure here leaves the migration fail-closed, which is the
# safe outcome: rpcd will answer "migration in progress" rather than mix
# runtimes. default_postinst has already handled boot enablement.
if [ -x /usr/libexec/easy-setup-migrate.uc ]; then
	if ! /usr/libexec/easy-setup-migrate.uc activate '$(VERSION)' >/dev/null; then
		printf '%s\n' 'Easy Setup: the upgrade could not be activated' >&2
		exit 1
	fi
fi

/etc/init.d/easy_setup restart >/dev/null 2>&1 || true

/etc/init.d/rpcd restart >/dev/null 2>&1 || true

# Confirms the runtime answers before the migration record is marked complete.
if [ -x /usr/libexec/easy-setup-migrate.uc ]; then
	/usr/libexec/easy-setup-migrate.uc finish '$(VERSION)' >/dev/null || \
		logger -t easy-setup "runtime did not confirm after upgrade"
fi

exit 0
endef

define Package/luci-app-easy-setup/postrm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] && exit 0
[ "$${PKG_UPGRADE}" = "1" ] && exit 0
[ "$$1" = "upgrade" ] && exit 0

# default_prerm has already stopped and disabled the service.
for asset in /www/luci-static/resources/view/easy_setup/*; do
    [ -L "$$asset" ] || continue
    if [ "$$(readlink "$$asset")" = "/tmp/luci-static/resources/view/easy_setup/$${asset##*/}" ]; then
        rm -f "$$asset"
    fi
done

rm -rf /tmp/easy_setup /tmp/luci-static/resources/view/easy_setup 2>/dev/null || true

rmdir /usr/share/ucode/luci/template/easy_setup 2>/dev/null || true
rmdir /www/luci-static/resources/view/easy_setup 2>/dev/null || true

rm -f /tmp/luci-indexcache /tmp/luci-modulecache /tmp/luci-*cache* 2>/dev/null || true

/etc/init.d/rpcd restart >/dev/null 2>&1 || true

exit 0
endef

$(eval $(call BuildPackage,luci-app-easy-setup))

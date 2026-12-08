import { withPluginApi } from "discourse/lib/plugin-api";

const PLUGIN_ID = "discourse-datasets";

export default {
  name: "discourse-datasets-admin-nav",

  initialize(container) {
    const currentUser = container.lookup("service:current-user");
    if (!currentUser?.admin) {
      return;
    }

    withPluginApi((api) => {
      api.setAdminPluginIcon(PLUGIN_ID, "database");
      api.addAdminPluginConfigurationNav(PLUGIN_ID, [
        {
          label: "discourse_datasets.admin.sync.tab_title",
          route: "adminPlugins.show.discourse-datasets-sync",
          description: "discourse_datasets.admin.sync.tab_description",
        },
      ]);
    });
  },
};

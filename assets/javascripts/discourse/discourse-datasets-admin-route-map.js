export default {
  resource: "admin.adminPlugins.show",
  path: "/plugins",

  map() {
    this.route("discourse-datasets-sync", { path: "sync" });
  },
};

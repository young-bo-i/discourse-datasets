import { service } from "@ember/service";
import { ajax } from "discourse/lib/ajax";
import DiscourseRoute from "discourse/routes/discourse";

// Dataset pages link related datasets by upstream slug; resolve the slug to
// its topic so in-app navigation does not need a full page load.
export default class DatasetLinkRoute extends DiscourseRoute {
  @service router;

  async beforeModel(transition) {
    const slug = transition.to.params.slug;
    const { url } = await ajax(`/datasets/${encodeURIComponent(slug)}.json`);
    this.router.replaceWith(url);
  }
}

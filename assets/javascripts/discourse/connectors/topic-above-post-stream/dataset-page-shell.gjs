import Component from "@glimmer/component";
import bodyClass from "discourse/helpers/body-class";

// Dataset topics render their own page in the first post; the stylesheet
// hides the topic chrome around it under this class.
export default class DatasetPageShell extends Component {
  static shouldRender(outletArgs, helper) {
    const { siteSettings } = helper;
    const categoryId = siteSettings.discourse_datasets_category_id;
    const topic = outletArgs?.model;

    return (
      siteSettings.discourse_datasets_enabled &&
      !!categoryId &&
      String(topic?.category_id) === String(categoryId)
    );
  }

  <template>{{bodyClass "ds-dataset-page"}}</template>
}

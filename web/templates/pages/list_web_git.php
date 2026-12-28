<?php
	$action_query = array_merge($domain_query, ["token" => $_SESSION["token"]]);
	// The confirmation dialog shows its message as HTML: values are escaped twice
	$git_modes = ["auto" => _("Automatic"), "manual" => _("Manual"), "off" => _("Off")];
?>
<!-- Begin toolbar -->
<div class="toolbar">
	<div class="toolbar-inner">
		<div class="toolbar-buttons">
			<a class="button button-secondary button-back js-button-back" href="/list/web/">
				<i class="fas fa-arrow-left icon-blue"></i><?= tohtml( _("Back")) ?>
			</a>
		</div>
		<div class="toolbar-buttons">
			<?php if ($read_only !== true) { ?>
				<a href="/edit/web/?<?= tohtml(http_build_query($action_query)) ?>" class="button button-secondary">
					<i class="fas fa-pencil icon-orange"></i><?= tohtml( _("Edit Domain")) ?>
				</a>
			<?php } ?>
			<?php if ($v_can_deploy) { ?>
				<a
					class="button data-controls js-confirm-action"
					href="/update/web-git/?<?= tohtml(http_build_query($action_query)) ?>"
					data-confirm-title="<?= tohtml( _("Deploy Now")) ?>"
					data-confirm-message="<?= tohtml(sprintf(_("Deploy the last commit of branch %s now? This can take a few minutes."), tohtml($git["BRANCH"]))) ?>"
				>
					<i class="fas fa-cloud-arrow-down icon-green"></i><?= tohtml( _("Deploy Now")) ?>
				</a>
			<?php } ?>
		</div>
	</div>
</div>
<!-- End toolbar -->

<div class="container">

	<div class="form-container form-container-wide">
		<h1 class="u-mb20"><?= tohtml( _("Git Deployments")) ?></h1>
		<?php show_alert_message($_SESSION); ?>

		<?php if ($v_overwrite && $v_can_deploy) { ?>
			<div class="u-mb20">
				<a
					class="button button-secondary button-danger data-controls js-confirm-action"
					href="/update/web-git/?<?= tohtml(http_build_query(array_merge($action_query, ["overwrite" => "yes"]))) ?>"
					data-confirm-title="<?= tohtml( _("Overwrite Files")) ?>"
					data-confirm-message="<?= tohtml(sprintf(_("Files in %s that are also in the repository will be overwritten. The others are kept. Continue?"), tohtml($git["PATH"]))) ?>"
				>
					<i class="fas fa-triangle-exclamation icon-red"></i><?= tohtml( _("Deploy and Overwrite Files")) ?>
				</a>
			</div>
		<?php } ?>

		<ul class="values-list u-mb20">
			<li class="values-list-item">
				<span class="values-list-label"><?= tohtml( _("Domain")) ?></span>
				<span class="values-list-value"><?= tohtml($v_domain) ?></span>
			</li>
			<li class="values-list-item">
				<span class="values-list-label"><?= tohtml( _("Repository")) ?></span>
				<span class="values-list-value"><?= tohtml($git["REPO"]) ?></span>
			</li>
			<li class="values-list-item">
				<span class="values-list-label"><?= tohtml( _("Branch")) ?></span>
				<span class="values-list-value"><?= tohtml($git["BRANCH"]) ?></span>
			</li>
			<li class="values-list-item">
				<span class="values-list-label"><?= tohtml( _("Directory")) ?></span>
				<span class="values-list-value"><?= tohtml($git["PATH"]) ?></span>
			</li>
			<li class="values-list-item">
				<span class="values-list-label"><?= tohtml( _("Mode")) ?></span>
				<span class="values-list-value"><?= tohtml($git_modes[$git["MODE"]]) ?></span>
			</li>
			<li class="values-list-item">
				<span class="values-list-label"><?= tohtml( _("Commit")) ?></span>
				<span class="values-list-value"><?= tohtml(empty($git["COMMIT"]) ? _("Not deployed yet") : substr($git["COMMIT"], 0, 10)) ?></span>
			</li>
		</ul>

		<div class="u-mb20">
			<label for="v_git_key" class="form-label"><?= tohtml( _("Deploy Key")) ?></label>
			<div class="clipboard">
				<input type="text" class="form-control clipboard-input js-copy-input" id="v_git_key" value="<?= tohtml($git["KEY"]) ?>" readonly>
				<button type="button" class="clipboard-button js-copy-button" title="<?= tohtml( _("Copy to clipboard")) ?>">
					<i class="fas fa-copy"></i>
				</button>
			</div>
			<small class="hint">
				<?= tohtml( _("Add this public key to the deploy keys of the repository, read access is enough. Public repositories with an https address do not need it.")) ?>
			</small>
		</div>

		<h2 class="u-mb10"><?= tohtml( _("History")) ?></h2>
		<?php if (empty($git["HISTORY"])) { ?>
			<p class="u-mb20"><?= tohtml( _("No deployments yet.")) ?></p>
		<?php } else { ?>
			<div class="units-table u-mb20">
				<div class="units-table-header">
					<div class="units-table-cell"><?= tohtml( _("Commit")) ?></div>
					<div class="units-table-cell"></div>
					<div class="units-table-cell"><?= tohtml( _("Message")) ?></div>
					<div class="units-table-cell u-text-center"><?= tohtml( _("Type")) ?></div>
					<div class="units-table-cell u-text-center"><?= tohtml( _("Result")) ?></div>
					<div class="units-table-cell u-text-center"><?= tohtml( _("Date")) ?></div>
				</div>
				<?php foreach ($git["HISTORY"] as $value) {
					$commit = substr($value["COMMIT"], 0, 10);
					$is_ok = $value["RESULT"] === "success";
					?>
					<div class="units-table-row">
						<div class="units-table-cell units-table-heading-cell u-text-bold">
							<span class="u-hide-desktop"><?= tohtml( _("Commit")) ?>:</span>
							<?= tohtml($commit === "" ? "-" : $commit) ?>
						</div>
						<div class="units-table-cell">
							<?php if ($v_can_deploy && $commit !== "" && $value["COMMIT"] !== $git["COMMIT"]) { ?>
								<ul class="units-table-row-actions">
									<li class="units-table-row-action" data-key-action="js">
										<a
											class="units-table-row-action-link data-controls js-confirm-action"
											href="/update/web-git/?<?= tohtml(http_build_query(array_merge($action_query, ["commit" => $value["COMMIT"]]))) ?>"
											title="<?= tohtml( _("Return to this commit")) ?>"
											data-confirm-title="<?= tohtml( _("Return to this commit")) ?>"
											data-confirm-message="<?= tohtml(sprintf(_("Return the files to commit %s? Changes made to the database are not reverted."), $commit)) ?>"
										>
											<i class="fas fa-arrow-rotate-left icon-highlight"></i>
											<span class="u-hide-desktop"><?= tohtml( _("Return to this commit")) ?></span>
										</a>
									</li>
								</ul>
							<?php } ?>
						</div>
						<div class="units-table-cell">
							<span class="u-hide-desktop u-text-bold"><?= tohtml( _("Message")) ?>:</span>
							<?= tohtml($value["SUBJECT"] === "" ? "-" : $value["SUBJECT"]) ?>
						</div>
						<div class="units-table-cell u-text-center-desktop">
							<span class="u-hide-desktop u-text-bold"><?= tohtml( _("Type")) ?>:</span>
							<?= tohtml($value["TYPE"] === "rollback" ? _("Rollback") : _("Deployment")) ?>
						</div>
						<div class="units-table-cell u-text-center-desktop">
							<span class="u-hide-desktop u-text-bold"><?= tohtml( _("Result")) ?>:</span>
							<i class="fas <?= $is_ok ? "fa-circle-check icon-green" : "fa-circle-xmark icon-red" ?>" title="<?= tohtml($is_ok ? _("Success") : _("Failed")) ?>"></i>
						</div>
						<div class="units-table-cell u-text-center-desktop">
							<span class="u-hide-desktop u-text-bold"><?= tohtml( _("Date")) ?>:</span>
							<?= tohtml(convert_datetime($value["DATE"] . " " . $value["TIME"])) ?>
						</div>
					</div>
				<?php } ?>
			</div>
		<?php } ?>

		<h2 class="u-mb10"><?= tohtml( _("Log of the Last Deployment")) ?></h2>
		<?php if (trim($v_log) === "") { ?>
			<p class="u-mb20"><?= tohtml( _("No log entries yet.")) ?></p>
		<?php } else { ?>
			<pre class="console-output u-max-height600 u-overflow-auto u-mb20" x-data x-init="$el.scrollTop = $el.scrollHeight"><?= tohtml($v_log) ?></pre>
		<?php } ?>
	</div>

</div>

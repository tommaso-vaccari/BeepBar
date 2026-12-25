using BeepBar.Core.Interop;
using BeepBar.Core.Interop.Contract;

namespace BeepBar.App;

/// <summary>A layout to choose in the first step.</summary>
internal sealed record OrganizeChoice(LayoutChoice Layout, string Title, string Detail, Values<string> Badges, bool IsEnabled);

/// <summary>A folder of the preview.</summary>
/// <param name="Files">At most three, only of a folder of «Dopo».</param>
/// <param name="More">«+ altri 2»</param>
internal sealed record OrganizeFolder(string Name, string Count, Values<OrganizeFile> Files, string? More);
internal sealed record OrganizeFile(string Name, bool IsMoved);

/// <summary>The sheet «Organizza le cartelle» in one language: the Mac's CourseOrganizeOverlay on the engine's ORGANIZE.</summary>
/// <param name="Progress">0 to 1, while files move.</param>
/// <param name="PlanId">The plan the user is looking at: only this one is carried out.</param>
internal sealed record OrganizePage(OrganizeSheetStep Step, string Title, string? Detail, string? Problem = null, bool IsLoading = false)
{
    public Values<OrganizeChoice> Choices { get; init; } = new([]);
    public LayoutChoice Target { get; init; }
    public bool CanContinue { get; init; }
    public long? PlanId { get; init; }
    public Values<OrganizeFolder> Before { get; init; } = new([]);
    public Values<OrganizeFolder> After { get; init; } = new([]);
    public Values<string> Notes { get; init; } = new([]);
    public bool MovesEditedFiles { get; init; }
    public string ApplyText { get; init; } = "";
    public bool CanApply { get; init; }
    public double Progress { get; init; }
    public LayoutChoice? Previous { get; init; }
    public bool CanUndo => Previous is not null;
}

/// <param name="Type">Moodle's name for the kind of module.</param>
/// <param name="Folder">The rule of the module, null where Moodle decides.</param>
internal sealed record ModuleRow(long Id, string Name, string Type, string Detail, string? Folder);
internal sealed record ModulePlan(string Id, long Module, string Title, string Summary, Values<string> Notes);

/// <summary>The sheet «Cartelle dei moduli» in one language: the Mac's ModuleDestinationsSheet on the engine's MODULE_FOLDERS.</summary>
/// <param name="Gone">Modules that are no longer on Moodle: only their rule is left.</param>
/// <param name="Editing">The module whose folder is being written.</param>
internal sealed record ModuleFoldersPage(string Course, bool IsLoading, bool IsWorking, bool CanChange, string? Problem,
    Values<ModuleRow> Modules, Values<ModuleRow> Gone, ModulePlan? Plan, long? Editing);

internal sealed class OrganizeBuilder(EngineText text)
{
    /// <param name="chosen">What the user picked in the first step, null before that.</param>
    public OrganizePage Build(OrganizeSheet sheet, string course, LayoutChoice? chosen)
    {
        // The generated enums have the members of LayoutChoice in the same order, and so has the contract.
        var target = (LayoutChoice)sheet.Target;
        switch (sheet.Step)
        {
            case OrganizeSheetStep.Choose:
                var picked = chosen ?? target;
                return new(sheet.Step, text.Format("how_do_you_want_to_organize_s_folders_76e14d", course), text["webeep_splits_files_into_the_sections_of_the_cou_a83587"], sheet.Problem, sheet.IsLoading)
                {
                    Choices = new(sheet.Choices.Select(choice => Choice(choice, sheet.ModuleNames, sheet.IsLoading))), Target = picked, MovesEditedFiles = sheet.MoveEditedFiles,
                    CanContinue = !sheet.IsLoading && sheet.Choices.Any(choice => (LayoutChoice)choice.Layout == picked && choice is { IsEnabled: true, IsCurrent: false }),
                };
            case OrganizeSheetStep.Preview:
                return new(sheet.Step, text["preview_93393c"].TrimEnd() + " " + Mode(target), sheet.Plan?.Summary, sheet.Problem, sheet.IsLoading)
                {
                    Target = target, PlanId = sheet.Plan?.Id, MovesEditedFiles = sheet.MoveEditedFiles, CanApply = sheet is { CanApply: true, Plan: not null },
                    Before = new((sheet.Plan?.Before ?? []).Select(folder => new OrganizeFolder(folder.Name, Files(folder.Count), new([]), null))),
                    After = new((sheet.Plan?.After ?? []).Select(folder => new OrganizeFolder(folder.Name, Files(folder.Count),
                        new(folder.Files.Select(file => new OrganizeFile(file.Name, file.IsMoved))), folder.More > 0 ? text.Format("more_26a3ad", folder.More) : null))),
                    Notes = new(sheet.Plan?.Notes ?? []), ApplyText = text[target == LayoutChoice.Webeep ? "restore_b3e6c2" : "organize_538a0f"],
                };
            case OrganizeSheetStep.Moving:
                long files = sheet.Plan?.MovingFiles ?? 0;
                return new(sheet.Step, text["moving_the_files_6881f4"], text.Format(files == 1 ? "OrganizeMoving_one" : "OrganizeMoving_other", files, course), sheet.Problem)
                {
                    Target = target, Progress = files > 0 ? Math.Clamp((double)sheet.MovedFiles / files, 0, 1) : 0,
                };
            default:
                var current = (LayoutChoice)sheet.Current;
                bool restored = current == LayoutChoice.Webeep;
                return new(sheet.Step, restored ? text.Format("follows_webeep_again_54f569", course) : text.Format(sheet.MovedFiles == 1 ? "OrganizeDone_one" : "OrganizeDone_other", sheet.MovedFiles, Mode(current)),
                    text[restored ? "the_folders_are_the_sections_of_the_course_page_01e900" : "new_files_from_webeep_land_in_the_right_folder_o_3a9393"], sheet.Problem)
                {
                    Target = current, MovesEditedFiles = sheet.MoveEditedFiles, Previous = (LayoutChoice?)(int?)sheet.Previous,
                };
        }
    }

    /// <summary>The engine did not open the sheet: it says why, and can only be closed.</summary>
    public OrganizePage Refused(string course, int status, bool recovering) => new(OrganizeSheetStep.Choose, text.Format("how_do_you_want_to_organize_s_folders_76e14d", course), null, Refusal(status, recovering));

    public ModuleFoldersPage Build(ModuleFoldersSheet sheet, string course, long? editing, string? discarded)
    {
        ModuleRow Row(ModuleFoldersSheetModulesItem module) => new(module.ModuleId, module.Name, module.Type, module.Detail, module.Folder);
        return new(course, sheet.IsLoading, sheet.IsWorking, sheet is { CanChange: true, IsLoading: false, IsWorking: false }, sheet.Problem,
            new(sheet.Modules.Where(module => module.IsAvailable).Select(Row)), new(sheet.Modules.Where(module => !module.IsAvailable).Select(Row)),
            sheet.Plan is { } plan && plan.Id != discarded ? new ModulePlan(plan.Id, plan.ModuleId, text.Format("ModuleFoldersPlan", plan.Name), plan.Summary, new(plan.Notes)) : null, editing);
    }

    public ModuleFoldersPage RefusedModules(string course, int status, bool recovering) => new(course, false, false, false, Refusal(status, recovering), new([]), new([]), null, null);

    private string Refusal(int status, bool recovering) => status switch
    {
        Status.NotSignedIn => text.Format("sign_in_to_815ec5", "WeBeep"),
        Status.State when recovering => text["beepbar_is_finishing_an_interrupted_operation_on_77eaa2"],
        Status.State => text["choose_the_materials_folder_in_settings_91e53a"],
        _ => text["course_could_not_be_read_6c104a"],
    };

    private OrganizeChoice Choice(OrganizeSheetChoicesItem choice, string[] modules, bool loading)
    {
        var (title, detail) = (LayoutChoice)choice.Layout switch
        {
            LayoutChoice.Module => ("by_module_03cd4d", modules.Length == 0 ? text["one_folder_per_module_as_in_the_course_programme_2a4228"]
                : text.Format("as_in_the_course_programme_1e4c5a", string.Join(", ", modules.Take(3).Select((name, index) => $"{index + 1} · {name}")))),
            LayoutChoice.Week => ("by_week_8029b1", text["one_folder_per_week_of_lessons_handy_for_reviewi_6e1a7b"]),
            _ => ("as_on_webeep_da76ef", text["the_sections_of_the_course_page_797108"]),
        };
        var badges = new List<string>(1);
        if (choice.IsRecommended && !choice.IsCurrent) badges.Add(text["recommended_a58497"]);
        if (choice.IsCurrent) badges.Add(text["current_182a1b"]);
        return new((LayoutChoice)choice.Layout, text[title], detail, new(badges), choice.IsEnabled && !loading);
    }

    private string Mode(LayoutChoice layout) => text[layout switch { LayoutChoice.Module => "by_module_af3b5e", LayoutChoice.Week => "by_week_514958", _ => "as_on_webeep_c228d7" }];
    private string Files(long count) => text.Plural("file_de516f_one", "file_de516f_other", count);
}

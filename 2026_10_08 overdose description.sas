
* ------------------------------------------------------------------------------------------ ;
* 1: Clean slate for SAS log and output;
* ------------------------------------------------------------------------------------------ ;
options ps=60 ls=180 nodate pageno=1;
dm log "clear;" continue; dm out "clear;" continue; 
ods html close;
ods listing;

* ------------------------------------------------------------------------------------------ ;
* 2: Assign libraries and macro variables;
* ------------------------------------------------------------------------------------------ ;

****************** dir and data should point to where new data are stored ******************; 
libname data    "S:\JHU_HIVcohorts\JHHCC\2025Q4"; 

*this is the administrative censoring date for the data - usually end of quarter about 4-5 months prior to data download; 
%let admindod='31dec2025'd; 
*this is the datestamp for all the final files and should be the date data were downloaded, but if major updates are done on the same data download this could change;
%let versiondt=06sep2026;

* ------------------------------------------------------------------------------------------ ;
* 3: create formats;
* ------------------------------------------------------------------------------------------ ;
* Formats tell SAS how to display a value in the output file.;
* these are useful for data cleaning and checking;
* do not generally apply custom formats to cleaned files because then files cannot be used without formats;
proc format; 
	value missing .="missing" other="non-missing"; 
	value $missing ""="missing" other="non-missing"; 
run;
	

* ------------------------------------------------------------------------------------------ ;
* 4: pull study sample for fatal overdose;
* these are people alive and enrolled in the cohort any time between Jan 2012 and Dec 2023 and they contribute person time the full time because
	deaths come from NDI plus matching; 
* ------------------------------------------------------------------------------------------ ;
proc sql; 
	create table sample_fatal as
	select id, 
           max('01jan2012'd,starty) as startdate format=mmddyy10., 
           min('31dec2023'd,dod) as stopdt format=mmddyy10.
	from data.flat_&versiondt.
	where dod>'01jan2012'd or dod=.; 
run;

	
* ------------------------------------------------------------------------------------------ ;
* 5: pull study sample for non-fatal diagnosed overdose;
* these are people followed from 2016 to end of administrative follow-up who have at least one clinic visit in the period
	need to include HIV primary care which may have been virtual during the pandemic or any visit in the HIV clinic; 
* ------------------------------------------------------------------------------------------ ;
* attended visits and time between them; 
data attendedvisits; 
	set data.visits_&versiondt. (where=(apptstatus="Arrived" and '01jan2014'd<=encounterdate<=&admindod.
			and (encounterlocation="In HIV clinic" 
				 or encountertype in ("HIV primary care","Initial"))));
	by id encounterdate; 
	lagdt=lag(encounterdate);
	if first.id then lagdt=.; 
run;

* Determine start date (when care first started, or jan 2016, whichever comes last);
* and stopdate which is defined separately for individuals that have been ;
*  - last seen within two years of a prior visit as date of final visit+2 years, date of death, or censoring (whichever comes first);
*  - last seen more than two years since a prior visit as a date of prior visit+2years (prior to current visit), date of death, or censoring (whichever comes first) ;
data sample_nonfatal (keep=id startdate stopdt where=(stopdt>startdate)); *keep only people with some follow-up; 
	merge attendedvisits (in=a) data.flat_&versiondt. (in=b keep=id starty dod); 
	by id; 
	if a and b; *keep only people who attended at least one visit during the study period; 
	retain startdate; 
	if first.id then timetmp=.; 
	else timetmp=encounterdate-lagdt; *otherwise check for time between visits; 
	if first.id then do; 
		if '01jan2014'd<encounterdate<='01jan2016'd then startdate=max('01jan2016'd,starty); *in care prior to study start; 
		else startdate=encounterdate; *otherwise start follow-up when they first visit during the study period; 
	end;
    * if this visit occurred more than two years after last visit, define stop date;
	if timetmp>730 then do; 
		stopdt=min(lagdt+730,dod,&admindod.); 
		output;
	end;
	if timetmp<=730 and last.id then do;
		stopdt=min(encounterdate+730,dod,&admindod.); 
		output;
	end;
	format startdate stopdt mmddyy10.; 
run;

data sample_nonfatal;
	set sample_nonfatal;
	by id stopdt;
	if first.id; 
run;


* ------------------------------------------------------------------------------------------ ;
* 6: pull study population, sample for PROs and re-weighting;
* ------------------------------------------------------------------------------------------ ;
* popn_PRO is everyone in the cohort having at least one attended visit while the question was asked...mid-may 2019, so say june 2019-mar 2025;
proc sql;
	create table popn_PRO as
	select id, 
           min(encounterdate) as startdate format=mmddyy10., 
           max(encounterdate) as stopdt format=mmddyy10.
	from (select * from data.visits_&versiondt. 
	 	  where apptstatus="Arrived" 
		  	/*include people who were in clinic in the year prior to the study period who might die or be hospitalizedat the start of the study period */
			and '01jun2019'd<=encounterdate<=&admindod.
			and (encounterlocation="In HIV clinic" 
				 or encountertype in ("HIV primary care","Initial")))
	group by id;
quit;

data popn_PRO;
	merge popn_PRO (in=a) data.flat_&versiondt. (in=b keep=id starty dod); 
	by id; 
	if a and b; 
	if startdate<starty then put "check: " id= startdate= starty=; 
	startdate=max(starty,'01jun2019'd,startdate); 
	if .<dod<'01jun2019'd then delete; 
run;

*add in covariates data anchored to a date... 
	these datasets are needed for a later step;
** has a prescription for drugs of interest;
* ------------------------------------------------------------------------------------------ ;
* 7: Create simplified categories of medications that patients where taking;
*    medications are one-hot encoded and startdate and endddate are retained for each;
*    patient and their medication(s);
* ------------------------------------------------------------------------------------------ ;
* antidepmed;
* antipsych;
* moodstab;
* buprenorphine;
* bup_nonmoud;
* naltrexone;
* methadone;
* meth_nonmoud;
* naloxone;
* benzo;
* opion_presc;

data meds; 
    set data.meds_&versiondt.; 
	if lowcase(medicationname) in ("citalopram","dapoxetine","escitalopram","fluoxetine","fluvoxamine","paroxetine","sertraline", /*ssris*/
								   "amitriptyline","amoxapine","clomipramine","desipramine","doxepin","imipramine","nortriptyline","protriptyline","trimipramine",/* tcas*/
								   "atomoxetine","desvenlafaxine","duloxetine","levomilnacipran","milnacipran","venlafaxine", /*snris*/
								   "bupropion","mirtazapine","trazodone","vilazodone","vortioxetine") /*atypical antidepressants*/
		then antidepmed=1;
	if lowcase(medicationname) in ("aripiprazole","clozapine","lurasidone","olanzapine","paliperidone","quetiapine","risperidone","ziprasidone",
								   "chlorpromazine hcl","haloperidol","haloperidol inject","loxapine","perphenazine","thiothixene") then antipsych=1;
	if lowcase(medicationname) in ("lithium","carbamazepine","divalproex","lamotrigine","gabapentin","topiramate") then moodstab=1; 
	* buprenorphine and methadone have indications other than OUD so need to restrict to fomulations used specifically for treating OUD; 
	if substr(medicationname,1,6) in ("SUBOXO","BUPREN") and 
		(form in ("Film") or route in ("Sublingual","film","sublingual")) and 
		route^="transdermal" then buprenorphine=1; 
	else if substr(medicationname,1,6) in ("SUBOXO","BUPREN") then bup_nonmoud=1; 
	if substr(medicationname,1,6) = "NALTREX" then naltrexone=1; 
	* buprenorphine and methadone have indications other than OUD so need to restrict to fomulations used specifically for treating OUD; 
	if substr(medicationname,1,6) = "METHAD" and 
		form in ("Liquid","Solution","Unspecified") and 
		route in ("Oral","oral","Unspecified") then methadone=1; 
	else if substr(medicationname,1,6) = "METHAD" then meth_nonmoud=1; 
	if medicationname="NALOXONE" then naloxone=1; 
	if lowcase(medicationname) in ("alprazolam","chlordiazepoxide","clobazam","clonazepam","clorazepate","diazepam","estazolam","flurazepam","lorazepam",
								   "midazolam","oxazepam","quazepam","remimazolam","temazepam","triazolam") then benzo=1; 
	if find(lowcase(medicationname),"oxycodone")>0 or find(lowcase(medicationname),"oxymorphone")>0 or find(lowcase(medicationname),"hydrocodone")>0 or 
	   find(lowcase(medicationname),"fentanyl")>0 or find(lowcase(medicationname),"morphine")>0 or find(lowcase(medicationname),"codeine")>0 or 
	   find(lowcase(medicationname),"tramadol")>0 or bup_nonmoud=1 or meth_nonmoud=1 then opioid_presc=1; 
	keep id startdate stopdate antidepmed antipsych moodstab buprenorphine methadone benzo opioid_presc meth_nonmoud bup_nonmoud naltrexone naloxone; 
run;

* ------------------------------------------------------------------------------------------ ;
* 8: Create simplified categories of diagnoses
*    diagnoses are one-hot encoded
* ------------------------------------------------------------------------------------------ ;
* auddx;
* ouddx;
* cuddx;
* bipolardx;
* schizdx;
* deprdx;
data dx; 
	set data.diagnoses_&versiondt.;
	if substr(dx,1,5) in ("305.0","F10.1","F10.2","V11.3") or substr(dx,1,3)="303" then auddx=1;;
	if substr(dx,1,5) in ("305.5","F11.1","304.0","304.7","F11.2") then ouddx=1; 
	if substr(dx,1,5) in ("305.6","F14.1","304.2","F14.2") then cuddx=1; 
	if substr(dx,1,5) in ("296.0","296.1","296.4","296.5","296.6","296.7") or dx in ("296.80","296.89") or substr(dx,1,4)="F31." then bipolardx=1;
	if substr(dx,1,8)="Schizoph" or substr(dx,1,3) in ("295","F20") then schizdx=1; 
	if (substr(dx,1,5) in ("296.2","296.3","Major") 
		or dx in ("F32.0","F32.1","F32.2","F32.3","F32.9","F33.0","F33.1","F33.2","F33.3","F33.8","F33.9") 
		or dx="Depression" /*major depressive disorder*/
		or dx="311" ) /*depressive disorder NOS*/ then deprdx=1; 
run;

* ------------------------------------------------------------------------------------------ ;
* Define macro to calculate relevant time window covariates near some date of interests ;
*   covariates include viral load, CD4, insurance type, mental health and substance use disorders, and others  ;
*   Assumes presence of lib "data" containing visits, lab measurements, etc
*   - arguments ;
*     - data: the dataset that defines the date type of interest for each patient;
*     - date: the column containing the date to which covariates are anchored ;
* ------------------------------------------------------------------------------------------ ;
%macro covs(data,date); 
proc sql; 
    ** viral load;
    * measured two years and up to 30 days after each appt ;
    * returns a row for each viral load measured in this time span ;
	create table vl as 
	select a.id, a.&date., b.vl, b.date, abs(a.&date.-b.date) as diff
	from &data. a
	left join (select id, vl, date from data.labswide_&versiondt. where vl>.) b
		on a.id=b.id and a.&date.-730<=b.date<=a.&date.+30
	order by a.id, a.&date., diff;

	** CD4; 
    * measured anytime prior to 30 days after an appt ;
    * returns a row for each cd4 measured in this time span ;
    * @KL@ is this the right logic? should it not be limited to 2 years before appt and up to 30 days after? ;
	create table cd4 as 
	select a.id, a.&date., b.cd4, b.date, abs(a.&date.-b.date) as diff
	from &data. a
	left join (select id, cd4, date from data.labswide_&versiondt. where cd4>.) b
		on a.id=b.id and .<b.date<=a.&date.+30
	order by a.id, a.&date., diff;

	*insurance; 
    * find insurance used for any visit one year prior to visit in &data. and up to 2 months after ;
    * this can include insurance used for visits that are not HIV clinic location or HIV primary care/inital ;
	create table ins as
	select a.id, a.&date., encounterinstype1 as ins
	from &data. a
	left join data.visits_&versiondt. b
		on a.id=b.id and a.&date.-365<=b.encounterdate<=a.&date.+60
	order by a.id, a.&date.; 
quit;

* keep only the VL and CD4 measured closest to the index date;
data vl (drop=date diff); set vl; by id &date.; if first.id or first.&date.; run;
data cd4 (drop=date diff); set cd4; by id &date.; if first.id or first.&date.; run;

*insurance; 
* per patient/visit indicate whether patient had;
* medicaid, medicare, private, otherpublic, uninsured, or publicins;
* during the time period
* publicins captures medicaid, medicare, and otherpublic
* and patients can have more than one option filled in;
data ins; 
    set ins; 
    by id &date.; 
	retain medicaid medicare private otherpublic uninsured; 
	if first.id or first.&date. then do; medicaid=.; medicare=.; private=.; otherpublic=.; uninsured=.; end;
	if ins="Medicaid" then medicaid=1;
	if ins="Medicare" then medicare=1;
	if ins="Private" then private=1; 
	if substr(ins,1,10) in ("Public - u","Other Publ","Ryan White") then otherpublic=1; 
	if ins = "Uninsured/self-pay" then uninsured=1; 
	if last.id or last.&date. then do; 
		publicins=max(medicaid,medicare,otherpublic); 
		if max(medicaid,medicare,otherpublic,private,uninsured)>. then do; 
			medicaid=max(medicaid,0); medicare=max(medicare,0); otherpublic=max(otherpublic,0); private=max(private,0); uninsured=max(uninsured,0); 
		end;
		output; 
	end;
run;

*mental health and substance use disorders; 
proc sql;
    * check whether or not mental health or substance use disorders have ever been recorded before each visit;
	create table dxall as 
	select a.id, a.&date., max(auddx) as auddx, max(ouddx) as ouddx, max(cuddx) as cuddx, max(bipolardx) as bipolardx, max(schizdx) as schizdx, max(deprdx) as everdepr
	from &data. a
	left join (select * from dx) b
		on a.id=b.id and .<diagnosisdate<a.&date.
	group by a.id, a.&date.; 

    * check whether or not depression has been diagnosed within the 365 days prior to a visit;
	create table dxrecent as 
	select a.id, a.&date., max(deprdx) as recentdepr
	from &data. a
	left join (select * from dx) b 
		on a.id=b.id and (a.&date.-365)<=diagnosisdate<a.&date.
	group by a.id, a.&date.; 
quit; 

proc sql; 
	*pull meds on board at the time of the date; 
	create table meds2 as 
	select a.id, a.&date., max(antidepmed) as antidepmed, max(antipsych) as antipsych, max(moodstab) as moodstab, max(buprenorphine) as buprenorphine, 
		max(methadone) as methadone, max(benzo) as benzo, max(opioid_presc) as opioid_presc, max(bup_nonmoud) as bup_nonmoud, max(meth_nonmoud) as meth_nonmoud, 
		max(naltrexone) as naltrexone, max(naloxone) as naloxone
	from &data. a 
	left join (select * from meds) b
		on a.id=b.id and (b.startdate<a.&date.<=b.stopdate) 
	group by a.id, a.&date.; 

	*pull history of meds; 
	create table meds3 as 
	select a.id, a.&date., max(antipsych) as everantipsych, max(buprenorphine) as everbuprenorphine, max(methadone) as evermethadone, max(opioid_presc) as everopioid
	from &data. a 
	left join (select * from meds) b
		on a.id=b.id and (.<b.startdate<a.&date.) /*they started the drug any time before or during the pro lookback period*/
	group by a.id, a.&date.; 
quit;

**substance reviews; 
* Check for any substance use as part of a review that overlaps with a visit date;
proc sql; 
	create table rev as 
	select a.id, a.&date., max(alcrev) as alcrev, max(hazalcrev) as hazalcrev, max(cocrev) as cocrev, max(herrev) as herrev, max(cursmkrev) as cursmkrev
	from &data. a
	left join data.substance_reviews_&versiondt. b
		on a.id=b.id and revstartdt<&date.<=revenddt
	group by a.id, a.&date.; 
quit; 

*other self-reported stuff; 
* Check for any patient reported substance use that was self reported 1.5 years prior to visit or up to 1 month after visit;
proc sql;
	create table pro as 
	select a.id, a.&date., max(b.alcint) as alcint_18mos, max(b.hazalcint) as hazalcint_18mos, max(b.cocint) as cocint_18mos, 
		max(b.herint) as herint_18mos, max(b.cursmkint) as cursmkint_18mos
	from &data. a
	left join data.interviews1_&versiondt. b
		on a.id=b.id and &date.-548<=prodt<=&date.+30
	group by a.id, a.&date.; 
quit;

* For each visit record a summary of the following during the year prior to the visit and 30 days after ;
* % of federal poverty level (median if multiple values listed);
* permanent housing and whether or not incarcerated in the last year;
proc sql;
	create table sdoh as 
	select a.id, a.&date., median(fpl) as fpl, max(housing_insec) as unstabhouse, max(incarc_in_last_year) as lastyearincarc
	from &data. a
	left join data.sdoh_&versiondt. b
	 	on a.id=b.id and &date.-365<=contact_date<=&date.+30
	group by a.id, a.&date.;
quit;

****** ADI;
* For each patient determine the area deprivation index of where they live;
* Then reduce this to whatever the area deprivation index is at the time of their last visit ;
proc sql;
	create table adi as
	select a.id, a.&date., movedate, adi_us, adi_state
	from &data. a
	left join data.adi_&versiondt. b
		on a.id=b.id and (&date.<movedate or movedate=.)
	order by a.id, a.&date., movedate; 
quit;

data adi; 
    set adi; 
    by id &date. movedate; 
    if last.&date. then output; 
run;

****** merge covariates in with the study population; 
data &data.;
	merge &data. (in=a) data.flat_&versiondt. (in=b drop=dt1stpos);
	by id; 
	if a and b; 
run;

data &data.; 
	merge &data. (in=a) vl cd4 dxall dxrecent rev meds2 meds3 pro sdoh ins adi; *medhx ;
	by id &date.; 
	if a; 
	if vl>200 then detvl=1; 
	else if vl>. then detvl=0; 
	timesincestarty=max(('01jun2019'd-starty)/365.25,0); 
	age=max(2019,year(starty))-birthyear; 
	if .<dod<='01jun2019'd or age=. then delete; 
	if .<aidsdt<max('01jun2019'd,starty) then aids0=1;
	else aids0=0; 
	if auddx=. then auddx=0; 
	if ouddx=. then ouddx=0; 
	if cuddx=. then cuddx=0; 
	if bipolardx=. then bipolardx=0; 
	if bipolardx=1 then do; everdepr=0; recentdepr=0; end;
	if schizdx=. then schizdx=0; 
	seriousmhdx=max(bipolardx,schizdx); 
	if everdepr=. then everdepr=0; 
	if recentdepr=. then recentdepr=0; 
	if antidepmed=. then antidepmed=0;
	if antipsych=. then antipsych=0;
	if moodstab=. then moodstab=0; 
	if buprenorphine=. then buprenorphine=0;
	if methadone=. then methadone=0;
	if benzo=. then benzo=0; 
	if meth_nonmoud=. then meth_nonmoud=0; 
	if bup_nonmoud=. then bup_nonmoud=0; 
	if naltrexone=. then naltrexone=0; 
	if naloxone=. then naloxone=0; 
	if opioid_presc=. then opioid_presc=0;
	if everopioid=. then everopioid=0;
	if everantipsych=. then everantipsych=0; 
	if everbuprenorphine=. then everbuprenorphine=0; 
	if evermethadone=. then evermethadone=0; 
	if everbuprenorphine=1 or evermethadone=1 then evermoud=1; 
	else evermoud=0; 
	hazalc=max(hazalcint_18mos,hazalcrev);
	opi=max(herint_18mos,herrev); 
	coc=max(cocint_18mos,cocrev); 
	if max(medicaid,medicare,otherpublic,private,uninsured)>. then do; 
		if publicins=. then publicins=0; if private=. then private=0;  
	end;
	if .<fpl<=300 then fplle300=1;
	else if fpl>300 then fplle300=0; 
	if fpl=. then fplle300=0; 
	if unstabhouse=. then unstabhouse=0;
	if lastyearincarc=. then lastyearincarc=0; 
run;

* delete temporary datasets created;
proc datasets nolist; 
	delete vl cd4 dxall dxrecent rev meds2 meds3 pro sdoh ins adi; 
quit;
%mend covs;

* add in covariates for patient reported outcomes ;
%covs(popn_PRO,startdate);

* ------------------------------------------------------------------------------------------ ;
* pull in outcomes; 
* ------------------------------------------------------------------------------------------ ;
****** self-reported OD is the other study sample; 
* ------------------------------------------------------------------------------------------ ;
* Summarize questions about substance use and recent (last 6 months) overdoses
* includes lifetime and recent (past 3 months) use of substances including cocaine, meth, oioid, sedatives, cannabis, stimulants, inhalents, and hallucinogens;
* ------------------------------------------------------------------------------------------ ;
data odquestion (rename=(prodt=indexprodt));
	set data.interviews1_&versiondt. (where=('01jun2019'd<=prodt<='31dec2025'd)); 
	by id prodt;
	if first.id or first.prodt; 
    * lifetime use;
	if assist_2019_1=1 or assist_2019_2=1 or assist_2019_3=1 or assist_2019_4=1 or assist_2019_5=1 or 
	   assist_2019_6=1 or assist_2019_7=1 or assist_2019_8=1 or assist_2019_9=1 or assist_2019_10=1 or assist_2019_79>1 then lifetimeuse=1;
	else if assist_2019_1>. or assist_2019_2>. or assist_2019_3>. or assist_2019_4>. or assist_2019_5>. or 
	   assist_2019_6>. or assist_2019_7>. or assist_2019_8>. or assist_2019_9>. or assist_2019_10>. or assist_2019_79=1 then lifetimeuse=0;
	if assist_2019_1=1 then lifetimecocaine=1; 
	else if assist_2019_1=2 then lifetimecocaine=0; 
	if assist_2019_2=1 then lifetimemeth=1;
	else if assist_2019_2=2 then lifetimemeth=0; 
	if assist_2019_3=1 or assist_2019_4=1 or assist_2019_5=1 then lifetimeopioid=1; 
	else if assist_2019_3=2 and assist_2019_4=2 and assist_2019_5=2 then lifetimeopioid=0; 
	if assist_2019_6=1 then lifetimesedatives=1; 
	else if assist_2019_6=2 then lifetimesedatives=0; 
	if assist_2019_7=1 then lifetimecannabis=1;
	else if assist_2019_7=2 then lifetimecannabis=0; 
	if assist_2019_8=1 then lifetimestimulants=1; 
	else if assist_2019_8=2 then lifetimestimulants=0; 
	if assist_2019_9=1 then lifetimeinhalents=1; 
	else if assist_2019_9=2 then liftimeinhalents=0; 
	if assist_2019_10=1 then lifetimehallucinogens=1;
	else if assist_2019_10=2 then lifetimehallucinogens=0; 
	*recent use; 
	if assist_2019_11>1 then recentcocaine=1;
	else if assist_2019_11=1 or lifetimecocaine=0 then recentcocaine=0;
	if assist_2019_18>1 then recentmeth=1; 
	else if assist_2019_18=1 or lifetimemeth=0 then recentmeth=0; 
	if assist_2019_25>1 or assist_2019_32>1 or assist_2019_39>1 then recentopioid=1; *25=heroin, 32=fentanyl, 39=narcotic pain meds;
	else if assist_2019_25=1 or assist_2019_32=1 or assist_2019_39=1 or lifetimeopioid=0 then recentopioid=0;
	if assist_2019_45>1 then recentsedatives=1; 
	else if assist_2019_45=1 or lifetimesedatives=0 then recentsedatives=0; 
	if assist_2019_52>1 then recentcannabis=1; *question specifies for non-medical use; 
	else if assist_2019_52=1 or lifetimecannabis=0 then recentcannabis=0;
	if assist_2019_59>1 then recentstimulants=1; *prescription stimulants for non-medical use; 
	else if assist_2019_59=1 or lifetimestimulants=0 then recentstimulants=0; 
	if assist_2019_65>1 then recentinhalants=1; 
	else if assist_2019_65=1 or lifetimeinhalents=0 then recentinhalants=0; 
	if assist_2019_71>1 then recenthallucinogens=1;
	else if assist_2019_71=1 or lifetimehallucinogens=0 then recenthallucinogens=0; 
	if assist_2019_11>1 or assist_2019_18>1 or assist_2019_25>1 or assist_2019_32>1 or assist_2019_39>1 or 
		assist_2019_45>1 or assist_2019_52>1 or assist_2019_59>1 or assist_2019_65>1 or assist_2019_71>1 then recentuse=1;
	else if assist_2019_11=1 or assist_2019_18=1 or assist_2019_25=1 or assist_2019_32=1 or assist_2019_39=1 or 
		assist_2019_45=1 or assist_2019_52=1 or assist_2019_59=1 or assist_2019_65=1 or assist_2019_71=1 then recentuse=0; 
    * overdose and number;
	if assist_2019_77=1 then od=0;
	else if assist_2019_77>1 then od=1; 
	odnum=assist_2019_77-1; 
	if assist_2019_77=. then odnum=0; 
	run;

* limit self-reported questions to those considered eligible from above;
data odquestion check;
	merge popn_PRO (in=a keep=id) odquestion (in=b);
	by id;
	if b and not a then output check; 
	if a and b then output odquestion; 
run;

*check on people who completed PROs but are not in the reference population; 
* spoiler: they really aren't in there. they must have completed a PRO at a visit that is not making it through our filters re providers in the clinic; 
/*proc sql; */
/*	create table check2 as */
/*	select * from data.visits_&versiondt. */
/*	where '01jun2019'd<=encounterdate<='31dec2025'd*/
/*		and id in (select distinct id from check); */
/*	create table check2 as */
/*	select * from data.diagnoses_&versiondt.*/
/*	where '01jun2019'd<=diagnosisdate<='31dec2025'd*/
/*		and id in (select distinct id from check); */
/*	create table check2 as */
/*	select * from data.labswide_&versiondt.*/
/*	where '01jun2019'd<=date<='31dec2025'd*/
/*		and id in (select distinct id from check); */
/*	quit;*/

*add in covariates for to dataset with information about substance use and overdoses;
%covs(odquestion,indexprodt);

proc sort data=odquestion out=check nodupkey; by id indexprodt; run;


* ------------------------------------------------------------------------------------------ ;
* pull non-fatal medical involved overdoses ; 
* ------------------------------------------------------------------------------------------ ;
*pull all hospitalizations with od discharge code; 
data hospdx (where=(admitdate>=starty)); 
    merge data.hospwide_&versiondt. (in=a) data.flat_&versiondt. (in=b keep=id starty); 
    by id; 
    if a and b; 
run;

* aggregate ICD-9/10 discharge codes to;
* od;
* opiod;
* cannabis;
* sedative;
* cocaine;
* stimulant;
* hallucinogen;
* inhalant;
* pyshoactive;
* antidep;
* other;
data hospdx (where=(od=1));
	set hospdx (where=('01jan2016'd<=admitdate<='31dec2025'd)); 
	array _dx dischargedx1-dischargedx101; 
	do over _dx; /*ref: cdc.gov/nchs/dhcs/drug-use/icd10-codes.htm*/
	/*ignoring T36 - poisoning by antibiotics
			   T37 - poisoning by anti-infectives and antiparasitics
			   T38 - poisoning by hormones and their synthetic substitutes
			   T39 - poisoning by nonopioid analgesics
			   T40.8 - poisoning by LSD
			   T40.9 - other hallucinogens
			   T41 - anesthetics and therapeutic gases 
			   T42.0 - hydantoin
			   T42.1 - iminostilbenes
			   T42.2 - succinimides and oxazolidinediones
			   T42.3 - barbiturates (none in data)
			   T42.5 - antiepileptics
			   T42.6 - antiepileptic and sedative-hypnotic drugs (none in data)
			   T42.7 - antiepileptic and sedative-hypnotic drugs (none in data)
			   T42.8 - antiparkinsonism drugs and central muscle-tone depressants (1 in data)
			   T43.3 - phenothiazine antipsychotics and neuroleptics
			   T43.4 - butyrophenone and thiothixene neuroleptics
			   T43.5 - unspecified antipsychotics and neuroleptics
			   T43.6 - psychostimulants
			   T43.8 - other psychotropic drug
			   T43.9 - unspecified psychotropic drug
			   T44. - drugs primarily affecting the autonomic nervous system
			   T45. - systemic and hematological agents not elsewhere classified
			   T46. - agents affecting the cardiovascular system
			   T47. - agents affecting the gastrointestinal system
			   T48. - agents acting on smooth and skeletal muscles and the respiratory system (1 in data)
			   T49. - agents affecting skin and mucous membranes (1 in data)
			   T50.0 - mineralocorticoids 
			   T50.1 - loop diuretics
			   T50.2 - carbonic-anhydrase inhibitors
			   T50.3 - water balance agents
			   T50.4 - uric acid metabolism
			   T50.5 - appetite depressants
			   T50.6 - antidotes and chelating agents
			   T50.7 - analeptics and opioid receptor antagonists (none in data)
			   T50.8 - diagnostic agents
			   T50.A - bacterial vaccines
			   T50.B - viral vaccines
			   T50.Z - other vaccines and biological substances*/
		if 	substr(_dx,1,6) in ("F11.12","F11.22","F11.92","F12.12","F12.22","F12.92","F13.12","F13.22","F13.92",
								"F14.12","F14.22","F14.92","F15.12","F15.22","F15.92","F16.12","F16.22","F16.92",
								"F18.12","F18.22","F18.92","F19.12","F19.22","F19.92",
								"965.00","965.01","965.02","965.09","E850.0","E850.1","E850.2") or /*this row is ICD-9*/ 
			substr(_dx,1,7) in ("T40.0X1","T40.0X2","T40.0X3","T40.0X4","T40.1X1","T40.1X2","T40.1X3","T40.1X4", /*T40.0 - opium, T40.1 - heroin*/
								"T40.2X1","T40.2X2","T40.2X3","T40.2X4","T40.3X1","T40.3X2","T40.3X3","T40.3X4", /*T40.2 - other opioids, T40.3 - methadone*/
								"T40.411","T40.412","T40.413","T40.414","T40.421","T40.422","T40.423","T40.424", /*T40.4 - synthetic narcotics, .41 - fentanyl, .42 - tramadol*/
								"T40.491","T40.492","T40.493","T40.494","T40.5X1","T40.5X2","T40.5X3","T40.5X4", /*T40.49 - other narcotics, T40.5 - cocaine*/
								"T40.601","T40.602","T40.603","T40.604","T40.691","T40.692","T40.693","T40.694", /*T40.60 - unspecified narcotics, T40.69 - other narcotics*/
								"T40.711","T40.712","T40.713","T40.714","T40.721","T40.722","T40.723","T40.724", /*T40.71 - cannabis, T40.72 - synthetic cannabinoids*/
								"T42.4X1","T42.4X2","T42.4X3","T42.4X4","T43.011","T43.012","T43.013","T43.014", /*T42.4X - benzodiazapines, T43.01 - tricyclic and tetracyclic antidepressants*/
								"T43.021","T43.022","T43.023","T43.024","T43.1X1","T43.1X2","T43.1X3","T43.1X4", /*T43.1 - monoamine-oxidase-inhibitor antidepressants*/
								"T43.201","T43.202","T43.203","T43.204","T43.211","T43.212","T43.213","T43.214", /*T43.2 - SSNRI*/
								"T50.901","T50.902","T50.903","T50.904","T50.911","T50.912","T50.913","T50.914", /*T50.9 - other and unspecified drugs*/
								"T50.991","T50.992","T50.993","T50.994") then od=1;
		if 	substr(_dx,1,6) in ("F11.12","F11.22","F11.92") 
			or substr(_dx,1,7) in ("T40.0X1","T40.0X2","T40.0X3","T40.0X4","T40.1X1","T40.1X2","T40.1X3","T40.1X4", /*T40.0 - opium, T40.1 - heroin*/
								"T40.2X1","T40.2X2","T40.2X3","T40.2X4","T40.3X1","T40.3X2","T40.3X3","T40.3X4", /*T40.2 - other opioids, T40.3 - methadone*/
								"T40.411","T40.412","T40.413","T40.414","T40.421","T40.422","T40.423","T40.424", /*T40.4 - synthetic narcotics, .41 - fentanyl, .42 - tramadol*/ 
								"T40.601","T40.602","T40.603","T40.604","T40.691","T40.692","T40.693","T40.694", /*T40.60 - unspecified narcotics, T40.69 - other narcotics*/
								"T40.491","T40.492","T40.493","T40.494") /*other narcotics*/
							then opioid=1; 
		if 	substr(_dx,1,6) in ("F12.12","F12.22","F12.92") 
			or substr(_dx,1,7) in ("T40.711","T40.712","T40.713","T40.714","T40.721","T40.722","T40.723","T40.724") 
							then cannabis=1; 
		if 	substr(_dx,1,6) in ("F13.12","F13.22","F13.92") 
			or substr(_dx,1,7) in ("T42.4X1","T42.4X2","T42.4X3","T42.4X4") then sedative=1;
		if 	substr(_dx,1,6) in ("F14.12","F14.22","F14.92") 
			or substr(_dx,1,7) in ("T40.5X1","T40.5X2","T40.5X3","T40.5X4") then cocaine=1; 
		if 	substr(_dx,1,6) in ("F15.12","F15.22","F15.92") then stimulant=1;
		if 	substr(_dx,1,6) in ("F16.12","F16.22","F16.92") then hallucinogen=1; 
		if 	substr(_dx,1,6) in ("F18.12","F18.22","F18.92") then inhalant=1;
		if 	substr(_dx,1,6) in ("F19.12","F19.22","F19.92") then psychoactive=1; 
		if  substr(_dx,1,7) in ("T43.011","T43.012","T43.013","T43.014", /*T43.01 - tricyclic and tetracyclic antidepressants*/
								"T43.021","T43.022","T43.023","T43.024","T43.1X1","T43.1X2","T43.1X3","T43.1X4", /*T43.1 - monoamine-oxidase-inhibitor antidepressants*/
								"T43.201","T43.202","T43.203","T43.204","T43.211","T43.212","T43.213","T43.214") /*T43.2 - SSNRI*/ then antidep=1;
		if  substr(_dx,1,7) in ("T50.901","T50.902","T50.903","T50.904","T50.911","T50.912","T50.913","T50.914", /*T50.9 - other and unspecified drugs*/
								"T50.991","T50.992","T50.993","T50.994") then other=1;
		end;
run;

title 'hospitalizations per person';
proc freq data=hospdx noprint; tables id / out=tmp; run;
proc freq data=tmp; tables count; run;


* ------------------------------------------------------------------------------------------ ;
* pull toxicology data per patient and collection date
* ------------------------------------------------------------------------------------------ ;
* Condense toxicology into:;
* opioid benzo barbiturate amphetamine cocaine buprenorphine antidepressant cannabis nicotine methadone alcohol naloxone pcp;
proc sort data=data.tox_&versiondt.; by id collectiondate; run;
proc freq data=data.tox_&versiondt.; tables testname; run;
data tox; 
	set data.tox_&versiondt.;
	by id collectiondate; 
	retain opioid benzo barbiturate amphetamine cocaine buprenorphine antidepressant cannabis nicotine methadone alcohol naloxone pcp;
	array _drugs opioid benzo barbiturate amphetamine cocaine buprenorphine antidepressant cannabis nicotine methadone alcohol naloxone pcp; 
	if first.id or first.collectiondate then do over _drugs; _drugs=.; end; 
	if testname in ("6-MAM","CODEINE","CODEINE/MORPHINE","DIHYDROCODEINE","FENTANYL","HYDROCODONE","HYDROMORPHONE","MEPERIDINE",
					"MORPHINE","NORFENTANYL","NORHYDROCODONE","NOROXYCODONE","OPIATE","OXYCODONE","OXYMORPHONE","PROPOXYPHENE",
					"TAPENTADOL","TRAMADOL") then do;
		if (result="Negative" or substr(result,1,1)="<") and opioid=. then opioid=0;
		else if result>"" then opioid=1;
	end;
    * (data includes an incorrect spelling of BENZODIAZEPINE);
	else if testname in ("ALPRAZOLAM","BENZODIAZAPINE","CHLORDIAZEPOXIDE","CLONAZEPAM","DIAZEPAM","FLURAZEPAM","LORAZEPAM","MIDAZOLAM",
					"NORDIAZEPAM","OXAZEPAM","TEMAZEPAM","TRIAZOLAM") then do;
		if (result="Negative" or substr(result,1,1)="<") and benzo=. then benzo=0;
		else if result>"" then benzo=1;
	end;
	else if testname in ("AMOBARBITAL","BARBITURATE","BUTABARBITAL","PENTOBARBITOL","PHENOBARBITAL","SECOBARBITOL") then do;
		if (result="Negative" or substr(result,1,1)="<") and barbiturate=. then barbiturate=0;
		else if result>"" then barbiturate=1;
	end;
	else if testname in ("AMPHETAMINE","MDA","MDEA","MDMA","METHAMPHETAMINE") then do;
		if (result="Negative" or substr(result,1,1)="<") and amphetamine=. then amphetamine=0;
		else if result>"" then amphetamine=1;
	end;
	else if testname in ("BENZOYLECGONINE","COCAINE") then do;
		if (result="Negative" or substr(result,1,1)="<") and cocaine=. then cocaine=0;
		else if result>"" then cocaine=1;
	end;
	else if testname in ("BUPRENORPHINE","NORBUPRENORPHINE") then do;
		if (result="Negative" or substr(result,1,1)="<") and buprenorphine=. then buprenorphine=0;
		else if result>"" then buprenorphine=1;
	end;
	else if testname in ("BUPROPION","HYDROXYBUPROPION") then do;
		if (result="Negative" or substr(result,1,1)="<") and antidepressant=. then antidepressant=0;
		else if result>"" then antidepressant=1;
	end;
	else if testname in ("CANNABINOID","MARIJUANA METAB","TETRAHYDROCANNABINOL","THC-COOH") then do;
		if (result="Negative" or substr(result,1,1)="<") and cannabis=. then cannabis=0;
		else if result>"" then cannabis=1;
	end;
	else if testname in ("COTININE","NICOTINE") then do;
		if (result="Negative" or substr(result,1,1)="<") and nicotine=. then nicotine=0;
		else if result>"" then nicotine=1;
	end;
	else if testname in ("EDDP","METHADONE") then do;
		if (result="Negative" or substr(result,1,1)="<") and methadone=. then methadone=0;
		else if result>"" then methadone=1;
	end;
	else if testname in ("ETHANOL","ETHYL ALCOHOL") then do;
		if (result="Negative" or substr(result,1,1)="<") and alcohol=. then alcohol=0;
		else if result>"" then alcohol=1;
	end;
	else if testname in ("NALOXONE") then do;
		if (result="Negative" or substr(result,1,1)="<") and naloxone=. then naloxone=0;
		else if result>"" then naloxone=1;
	end;
	else if testname in ("PHENCYCLIDINE") then do;
		if (result="Negative" or substr(result,1,1)="<") and pcp=. then pcp=0;
		else if result>"" then pcp=1;
	end;
    * do not create a flag from these tests - they are not of interest;
	else if testname in ("ACETAMINOPHEN","SALICYLATE","METHANOL","ETHYLENE GLYCOL","PHENTERMINE","METHYLPHENIDATE") then;
	* make sure to check that all tests in the tox file have been considered; 
	else put "test name not in list: " testname=; 
	if last.id or last.collectiondate then output; 
	drop testname result units reference; 
run;

* For all hospitalizations with an overdose discharge, find toxicology reports that occurred within 7 days prior to;
*    hospital admission and up to 7 days after hospital discharge;
proc sql; 
	create table hosp_tox as
	select a.id, a.admitdate, max(b.opioid) as opioidtox, max(b.cocaine) as cocainetox, max(b.benzo) as benzotox, max(b.barbiturate) as barbituratetox, max(b.amphetamine) as amphetaminetox
	from hospdx a
	left join tox b
	on a.id=b.id and a.admitdate-7<=b.collectiondate<=dischargedate+7
	group by a.id, a.admitdate; 
quit;

* If opioid or cocaine part of diagnosis or toxicology, flag separately for those substances;
data hosp_tox; 
	merge hospdx (rename=(opioid=opioiddx cocaine=cocainedx psychoactive=psychoactivedx sedative=sedativedx) drop=stimulant cannabis hallucinogen inhalant)
		  hosp_tox; 
	by id admitdate; 
	if opioiddx=1 or opioidtox=1 then opioid=1;
	if cocainedx=1 or cocainetox=1 then cocaine=1; 
run;

title 'hospitalizations'; 
proc freq data=hosp_tox; tables dischargedate; format dischargedate year4.; run;
proc freq data=hosp_tox; 
	tables opioid*opioidtox*opioiddx*cocaine*cocainetox*cocainedx opioid cocaine opioid*cocaine/ list missing; 
	where '01jan2016'd<=dischargedate<='31dec2025'd; 
run;


* Find all outpatient diagnoses for patients in the study population (only keep diagnoses after their enrollment into the cohort);
data outdx (where=(diagnosisdate>=starty)); 
    merge data.diagnoses_&versiondt. (in=a) 
          data.flat_&versiondt. (in=b keep=id starty); 
    by id; 
    if a and b; 
run;

* identify overdose diagnoses in the study period;
* Reduce ICD codes to whether or not an overdose occurred, a diagnosis of opioid, cannabis, sedative, cocaine, stimulant, hallucinogen, inhalant, ;
* pschyoactive, antidepressive, or other unspecified drugs;
* These are condensed across all diagnoses in this time period to one observation per date where an overdose was diagnosed;
data outdx (where=(od=1));
	set outdx (where=('01jan2016'd<=diagnosisdate<='31dec2025'd)); 
	by id diagnosisdate; 
	retain od opioid cannabis sedative cocaine stimulant hallucinogen inhalant psychoactive antidep other; 
	if first.diagnosisdate then do; od=.; opioid=.; cannabis=.; sedative=.; cocaine=.; stimulant=.; hallucinogen=.; inhalant=.; psychoactive=.; antidep=.; other=.; end;
	if 	substr(dx,1,6) in ("F11.12","F11.22","F11.92","F12.12","F12.22","F12.92","F13.12","F13.22","F13.92",
							"F14.12","F14.22","F14.92","F15.12","F15.22","F15.92","F16.12","F16.22","F16.92",
							"F18.12","F18.22","F18.92","F19.12","F19.22","F19.92",
							"965.00","965.01","965.02","965.09","E850.0","E850.1","E850.2") or /*this row is ICD-9*/ 
		substr(dx,1,7) in ("T40.0X1","T40.0X2","T40.0X3","T40.0X4","T40.1X1","T40.1X2","T40.1X3","T40.1X4", /*T40.0 - opium, T40.1 - heroin*/
							"T40.2X1","T40.2X2","T40.2X3","T40.2X4","T40.3X1","T40.3X2","T40.3X3","T40.3X4", /*T40.2 - other opioids, T40.3 - methadone*/
							"T40.411","T40.412","T40.413","T40.414","T40.421","T40.422","T40.423","T40.424", /*T40.4 - synthetic narcotics, .41 - fentanyl, .42 - tramadol*/
							"T40.491","T40.492","T40.493","T40.494","T40.5X1","T40.5X2","T40.5X3","T40.5X4", /*T40.49 - other narcotics, T40.5 - cocaine*/
							"T40.601","T40.602","T40.603","T40.604","T40.691","T40.692","T40.693","T40.694", /*T40.60 - unspecified narcotics, T40.69 - other narcotics*/
							"T40.711","T40.712","T40.713","T40.714","T40.721","T40.722","T40.723","T40.724", /*T40.71 - cannabis, T40.72 - synthetic cannabinoids*/
							"T42.4X1","T42.4X2","T42.4X3","T42.4X4","T43.011","T43.012","T43.013","T43.014", /*T42.4X - benzodiazapines, T43.01 - tricyclic and tetracyclic antidepressants*/
							"T43.021","T43.022","T43.023","T43.024","T43.1X1","T43.1X2","T43.1X3","T43.1X4", /*T43.1 - monoamine-oxidase-inhibitor antidepressants*/
							"T43.201","T43.202","T43.203","T43.204","T43.211","T43.212","T43.213","T43.214", /*T43.2 - SSNRI*/
							"T50.901","T50.902","T50.903","T50.904","T50.911","T50.912","T50.913","T50.914", /*T50.9 - other and unspecified drugs*/
							"T50.991","T50.992","T50.993","T50.994") then od=1;
		if 	substr(dx,1,6) in ("F11.12","F11.22","F11.92","965.00","965.01") 
			or substr(dx,1,7) in ("T40.0X1","T40.0X2","T40.0X3","T40.0X4","T40.1X1","T40.1X2","T40.1X3","T40.1X4", /*T40.0 - opium, T40.1 - heroin*/
								"T40.2X1","T40.2X2","T40.2X3","T40.2X4","T40.3X1","T40.3X2","T40.3X3","T40.3X4", /*T40.2 - other opioids, T40.3 - methadone*/
								"T40.411","T40.412","T40.413","T40.414","T40.421","T40.422","T40.423","T40.424", /*T40.4 - synthetic narcotics, .41 - fentanyl, .42 - tramadol*/ 
								"T40.601","T40.602","T40.603","T40.604","T40.691","T40.692","T40.693","T40.694", /*T40.60 - unspecified narcotics, T40.69 - other narcotics*/
								"T40.491","T40.492","T40.493","T40.494") /*other narcotics*/
							then opioid=1; 
		if 	substr(dx,1,6) in ("F12.12","F12.22","F12.92") 
			or substr(dx,1,7) in ("T40.711","T40.712","T40.713","T40.714","T40.721","T40.722","T40.723","T40.724") 
							then cannabis=1; 
		if 	substr(dx,1,6) in ("F13.12","F13.22","F13.92") 
			or substr(dx,1,7) in ("T42.4X1","T42.4X2","T42.4X3","T42.4X4") then sedative=1;
		if 	substr(dx,1,6) in ("F14.12","F14.22","F14.92") 
			or substr(dx,1,7) in ("T40.5X1","T40.5X2","T40.5X3","T40.5X4") then cocaine=1; 
		if 	substr(dx,1,6) in ("F15.12","F15.22","F15.92") then stimulant=1;
		if 	substr(dx,1,6) in ("F16.12","F16.22","F16.92") then hallucinogen=1; 
		if 	substr(dx,1,6) in ("F18.12","F18.22","F18.92") then inhalant=1;
		if 	substr(dx,1,6) in ("F19.12","F19.22","F19.92") then psychoactive=1; 
		if  substr(dx,1,7) in ("T43.011","T43.012","T43.013","T43.014", /*T43.01 - tricyclic and tetracyclic antidepressants*/
								"T43.021","T43.022","T43.023","T43.024","T43.1X1","T43.1X2","T43.1X3","T43.1X4", /*T43.1 - monoamine-oxidase-inhibitor antidepressants*/
								"T43.201","T43.202","T43.203","T43.204","T43.211","T43.212","T43.213","T43.214") /*T43.2 - SSNRI*/ then antidep=1;
		if  substr(dx,1,7) in ("T50.901","T50.902","T50.903","T50.904","T50.911","T50.912","T50.913","T50.914", /*T50.9 - other and unspecified drugs*/
								"T50.991","T50.992","T50.993","T50.994") then other=1;
	if last.diagnosisdate then output;
run;

* limit diagnoses to those occurring during the study period to people in the study sample;
data outdx (where=(od=1)); 
	merge sample_nonfatal (in=a keep=id startdate stopdt) outdx (in=b); 
	by id; 
	if a and b and startdate<=diagnosisdate<=stopdt; 
run;

* determine what kind of clinical encounter and in what department led to the diagnosis in these patients with a non-fatal overdose;
proc sql;
	create table outdx2 as
	select a.*, b.encountertype, b.department
	from outdx a
	left join (select * from data.visits_&versiondt. where apptstatus="Arrived") b
		on a.id=b.id and a.diagnosisdate=b.encounterdate;
quit;

* aggregate over all visits and determine whether or not diagnoses happened at the four main types of encounters/departments;
* ED, HIV Care, psychiatric or mental healh, or other subspecialty.;
data outdx2;
	set outdx2; 
	by id diagnosisdate; 
	retain ed HIVcare psychMHSA othersubspecialty; 
	if first.id or first.diagnosisdate then do; ed=.; HIVcare=.; psychMHSA=.; othersubspecialty=.; end;
	if encountertype="Emergency Department" then ed=1; 
	if encountertype="HIV primary care" then HIVcare=1; 
	if encountertype="Substance abuse" or encountertype="Mental Health" or department="Psychiatry" then psychMHSA=1; 
	if encountertype="Subspecialty care" and department^="Psychiatry" then othersubspecialty=1; 
	if last.id or last.diagnosisdate then output; 
	drop encountertype department; 
run;

* Find toxicology reports that happened in the week prior or subsequent to the diagnoses above;
proc sql; 
	create table outdx_tox as
	select a.id, a.diagnosisdate, max(b.opioid) as opioidtox, max(b.cocaine) as cocainetox, max(b.benzo) as benzotox, 
           max(b.barbiturate) as barbituratetox, max(b.amphetamine) as amphetaminetox
	from outdx2 a
	left join tox b
	on a.id=b.id and a.diagnosisdate-7<=b.collectiondate<=diagnosisdate+7
	group by a.id, a.diagnosisdate; 
quit;

* Add in the diagnoses and the aggregated encounter/department types;
* Now we have a table of individuals who had a diagnosed nonfatal overdose during the study, ;
* the type of encounter that led to this diagnosis, and the toxicology reports that happened close to the;
* diagnosis;
data outdx_tox; 
	merge outdx2 (rename=(opioid=opioiddx cocaine=cocainedx psychoactive=psychoactivedx) 
                  drop=cannabis sedative stimulant hallucinogen inhalant antidep other) 
		  outdx_tox; 
	by id diagnosisdate; 
	if opioiddx=1 or opioidtox=1 then opioid=1;
	if cocainedx=1 or cocainetox=1 then cocaine=1; 
run;

title 'outpatient diagnoses'; 
proc freq data=outdx_tox noprint; tables id / out=tmp; run;
proc freq data=tmp; tables count;
proc freq data=outdx_tox; 
	tables opioid*opioidtox*opioiddx*cocaine*cocainetox*cocainedx opioid cocaine opioid*cocaine / list missing; 
	tables ed*hivcare*psychMHSA / list missing;
	run;

* ------------------------------------------------------------------------------------------ ;
* pull in fatal overdoses; 
* ------------------------------------------------------------------------------------------ ;
*deaths; 

* For all patients ever in the HIV CC, merge with cause of death data and scan the underlying/primary COD and second CODs for overdose;
data dth; 
	merge data.flat_&versiondt. (in=a keep=id dod) 
		  data.causeofdeath_&versiondt. (in=b); 
	by id; 
	if b; 
	length odcc_codes $25.; 
	array _dx secondarycod1-secondarycod11; 
	do over _dx; /*ref: ncbi.nlm.nih.gov/books/NBK574248/ */
		if substr(_dx,1,3) in ("T40",/*t40.1=heroin, t40.2=oxy, t40.3=methadone, t40.4=synthetic opioid, t40.5=cocaine*/
							   "T43",/*methamphetamine*/
							   "T44","T50") then odcc=1;
		if substr(_dx,1,5) in ("T40.1","T40.2","T40.3","T40.4") then opioid_odcc=1;
		if substr(_dx,1,5) in ("T40.5") then cocaine_odcc=1;
		if substr(_dx,1,3) = "T43" then meth_odcc=1; 
		if substr(_dx,1,5) in ("R78.0","T51.0","T51.1","T51.9","F10.2") or substr(_dx,1,3) in ("X45","X65","Y15") then alc_odcc=1; 
		if substr(_dx,1,3) in ("T40",/*t40.1=heroin, t40.2=oxy, t40.3=methadone, t40.4=synthetic opioid, t40.5=cocaine*/
							   "T43",/*methamphetamine*/
							   "T44","T50","T51","R78") then odcc_codes=catx(" ",odcc_codes,_dx); 
	end;
	if substr(primarycod,1,3) in ("X40","X41","X42","X43","X44", /*unintentional*/
							   "X45", /*alcohol*/
							   "X60","X61","X62","X63","X64", /*suicide*/
							   "X65", /*alcohol*/
							   "X85", /*homicide*/
							   "F11","F12","F13","F14","F15","F16","F18","F19", /*substance use disorders*/
							   "Y10","Y11","Y12","Y13","Y14","Y15", /*poisoning with undetermined intent*/
							   "965") then odpc=1; 
run;

* limit to deaths that occurred in the study period to people in the study sample, and flag as overdose death if 
*    underlying causes of death due to alcohol, drugs or suicide and there is a secondary COD related to drug poisoning;
data dth; 
	merge sample_fatal (in=a keep=id) 
          dth (in=b where=('01jan2012'd<=dod<='30oct2025'd)); 
	by id; 
	if a and b; 
	if odpc=1 and odcc=1 then oddth=1; 
	if oddth=. then nonoddth=1;
run;

* look at how often opioids, cocaine, or methamphetamin is a contributing cause of death but death is not coded an overdose as primary cause; 
title 'fatal od';
proc freq data=dth; 
	tables dod;
	tables oddth*nonoddth oddth*opioid_odcc oddth*cocaine_odcc oddth*meth_odcc oddth*alc_odcc / missing;
	format dod year4.; 
	where '01jan2012'd<=dod<='31dec2023'd; 
run;

** all the outcomes that are not self-reported; 
/*data medoddx;*/
/*	set outdx (rename=(diagnosisdate=meddxdate opioid=opioid_od) in=a)*/
/*		hospdx (rename=(dischargedate=meddxdate opioid=opioid_od) in=b)*/
/*		dth (rename=(dod=meddxdate oddth=od opioid_odcc=opioid_od) where=(od=1) in=c); */
/*	if a then dxtype=1; *outpatient; */
/*	if b then dxtype=2; *inpatient; */
/*	if c then dxtype=3; *fatal; */
/*	keep id meddxdate od dxtype opioid_od; */
/*	run;*/

** get denominator for rates - FATAL OD; 
** add in time-updated variable values for each year; 
title 'fatal od';
data sample_fatal2;
	merge sample_fatal (in=a) data.flat_&versiondt. (in=b); 
	by id; 
	if a and b; 
	do year=year(startdate) to year(stopdt); 
		if year(startdate)=year(stopdt) then 
            py=(stopdt-startdate)/365.25; 
		else if year=year(startdate) then 
            py=(mdy(12,31,year)-startdate)/365.25; *person time contribution is from start date until end of the year; 
		else if year=year(stopdt) then 
            py=(stopdt-mdy(1,1,year))/365.25; *person time contribution is from start of year until stop date; 
		else py=1; *otherwise contribute a full year of person time; 
		age=year-birthyear; 
		if . < age<40 then agegroup = 0;
		if 40<=age<50 then agegroup = 1; 
		if 50<=age<60 then agegroup = 2; 
		if 60<=age    then agegroup = 3; 
		yrsincare = floor((mdy(12,31,year)-starty)/365.25);
		if 0<=yrsincare<5 then incaregroup = 0; 
		if 5<=yrsincare<10 then incaregroup = 1; 
		if 10<=yrsincare then incaregroup = 2; 
		output;
	end;
run;

* Determine whether or not a patient who had a fatal overdose had an HIV primary care appt ;
* in the same year as their death - this variable is intended to determine how many fatal ODs are to patients who are still engaged in care;
proc sql; 
	create table tmp as
	select a.id, a.year, max(b.incare) as incare
	from sample_fatal2 a
	left join (select id, 
					  year(encounterdate) as year, 
					  1 as incare 
               from data.visits_&versiondt 
               where (encountertype in ("Initial","HIV primary care") and apptstatus="Arrived")) b
	on a.id=b.id and a.year=b.year
	group by a.id, a.year; 
quit; 

data sample_fatal2; 
    merge sample_fatal2 tmp; 
    by id year; 
    if incare=. then incare=0; 
run;

/*proc freq data=sample_fatal2; tables incare; run;*/
* sum person-years of follow-up among study sample of people at risk of fatal overdose;
* stratified by year of death and other covariates for calculating rates;
proc means data=sample_fatal2 sum nway noprint;
	var py;
	class year birthmale black agegroup idu incare incaregroup;
	output out=fatalpy (drop=_type_) sum=py; 
run;

** get numerator for rates; 
* For individuals with an overdose death during the study period, determine year of death, age of death (grouped), and years in care (grouped);
* to run a Poisson model and calculate rates, continuous variables get categorized; 
data dth2;
	merge dth (in=a keep=id oddth nonoddth) 
          data.flat_&versiondt. (in=b); 
	by id; 
	if a and b; 
	year=year(dod); 
	age=year-birthyear; 
	if . < age<40 then agegroup = 0;
	if 40<=age<50 then agegroup = 1; 
	if 50<=age<60 then agegroup = 2; 
	if 60<=age    then agegroup = 3; 
	yrsincare = floor((mdy(12,31,year)-starty)/365.25);
	if 0<=yrsincare<5 then incaregroup = 0; 
	if 5<=yrsincare<10 then incaregroup = 1; 
	if 10<=yrsincare then incaregroup = 2; 
run;

* Add covariate for whether or not patients who died had an HIV primary care appt in the same year as death;
data dth2; 
    merge dth2 (in=a) 
          tmp; 
    by id year; 
    if a; 
    if incare=. then incare=0; 
run;

* Determine number of overdose deaths and non overdose deaths in each strata of calendar year and other covariates (cross-tabbed);
proc means data=dth2 sum nway noprint;
	var oddth nonoddth;
	class year birthmale black agegroup idu incare incaregroup;
	output out=fatalevent (drop=_type_ _freq_) sum=deaths nonoddth; 
run;

* Now merge number of fatal events (both types--the numerator) and person-years of follow-up (denominator) by covariates of interest;
* Also calculate log person-years of f/u per combination of covariates for inclusion as the offset in the Poisson model;
data fatalrates;
	merge fatalpy (in=a) fatalevent (in=b); 
	by year birthmale black agegroup idu incare incaregroup;  
	if a and b; 
	lnpy=log(py); 
run;

* ------------------------------------------------------------------------------------------ ;
* Define macro to calculate rates of an outcome, grouped by 1 covariate;
*   - arguments ;
*     - order: Order of the results in dataset built by repeated calls to macro.
*     - var: covariate to group by;
*     - data: data being aggregated;
*     - outcome: outcome to sum up by &var (in addition to person-years); 
* ------------------------------------------------------------------------------------------ ;
%macro ratesby(order,var,data,outcome); 
* sum the number of person-years and the outcome of interest by the grouping variable;
proc means data=&data. n sum nway noprint;
	var py &outcome.;
	class &var.; 
	output out=&data._&var. sum=py &outcome.; 
run;

* Calculate the rate of the outcome per 1,000 person-years (still grouped by &var.);
data &data._&var. (drop=_type_ _freq_ rename=(&var.=value)); 
    length label print $ 20; 
    order=&order.; label="&var."; 
    set &data._&var.; 
    rate=&outcome./py*1000; 
	se=sqrt(&outcome./(py**2)); 
	lcl=(&outcome./py-1.96*se)*1000; 
	ucl=(&outcome./py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;

* Build a dataset where rates are calculated for different grouping categories;
* append the dataset to a table that will get output for the paper of the covariate-specific rates; 
* Delete calculated dataset;
proc append base=&data._rates data=&data._&var.; run;
proc datasets nolist; delete &data._&var.; quit;
%mend ratesby; 

*overall rate of fatal OD; 
title 'fatal overdoses 2012-2023';
proc means data=fatalrates sum noprint; 
    var py deaths; 
    output out=fatalrates_total sum=py deaths; 
run;

*this is the dataset to which stratum-specific rates will be appended; 
data fatalrates_rates (drop=_type_ _freq_); 
    length label print $ 20; order=0; 
    label="total"; value=0; 
    set fatalrates_total; 
    rate=deaths/py*1000; 
	se=sqrt(deaths/(py**2)); 
	lcl=(deaths/py-1.96*se)*1000; 
	ucl=(deaths/py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;

*calculate rate of fatal overdoses in the same period for which we have non-fatal overdoses measured for apples to apples comparison; 
title 'fatal overdoses 2019-2023'; 
proc means data=fatalrates n sum noprint; 
    where 2019<=year<=2023; 
    var py deaths; 
    output out=fatalrates_19_23 sum=py deaths; 
run;

data fatalrates_19_23 (drop=_type_ _freq_); 
    set fatalrates_19_23; 
    rate=deaths/py*1000; 
	se=sqrt(deaths/(py**2)); 
	lcl=(deaths/py-1.96*se)*1000; 
	ucl=(deaths/py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;
proc print data=fatalrates_19_23 noobs; run;

*overall rate of other deaths; 
title 'other deaths 2012-2023';
proc means data=fatalrates n sum noprint; 
    var py nonoddth; 
    output out=otherdthrates_total sum=py nonoddth; 
run;

data otherdthrates_total (drop=_type_ _freq_); 
    set otherdthrates_total; 
    rate=nonoddth/py*1000; 
	se=sqrt(nonoddth/(py**2)); 
	lcl=(nonoddth/py-1.96*se)*1000; 
	ucl=(nonoddth/py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;

proc print data=otherdthrates_total noobs; run;

title 'other deaths 2019-2023';
proc means data=fatalrates n sum noprint; 
    where 2019<=year<=2023; 
    var py nonoddth; 
    output out=otherdthrates_total sum=py nonoddth; 
run;

data otherdthrates_total (drop=_type_ _freq_); 
    set otherdthrates_total; 
    rate=nonoddth/py*1000; 
	se=sqrt(nonoddth/(py**2)); 
	lcl=(nonoddth/py-1.96*se)*1000; 
	ucl=(nonoddth/py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;
proc print data=otherdthrates_total noobs; run;
title 'fatal overdoses stratified'; 

* Calculate rates of fatalities, one covariate at a time;
*  - Rates of overdose fatalities are assembled into one long dataset;
%ratesby(1,year,fatalrates,deaths); 
%ratesby(2,birthmale,fatalrates,deaths); 
%ratesby(3,black,fatalrates,deaths); 
%ratesby(4,agegroup,fatalrates,deaths); 
%ratesby(5,idu,fatalrates,deaths); 
%ratesby(6,incare,fatalrates,deaths); 
%ratesby(7,incaregroup,fatalrates,deaths); 


** get denominator for rates - NON-FATAL OD; 
** add in time-updated variable values for each year that people are under follow-up; 
data sample_nonfatal2;
	merge sample_nonfatal (in=a) 
          data.flat_&versiondt. (in=b); 
	by id; 
	if a and b; 
	do year=year(startdate) to year(stopdt); 
		if year(startdate)=year(stopdt) then py=(stopdt-startdate)/365.25; 
		else if year=year(startdate) then py=(mdy(12,31,year)-startdate)/365.25; *person time contribution is from start date until end of the year; 
		else if year=year(stopdt) then py=(stopdt-mdy(1,1,year))/365.25; *person time contribution is from start of year until stop date; 
		else py=1; *otherwise contribute a full year of person time; 
		age=year-birthyear; 
		if . < age<40 then agegroup = 0;
		if 40<=age<50 then agegroup = 1; 
		if 50<=age<60 then agegroup = 2; 
		if 60<=age    then agegroup = 3; 
		yrsincare = floor((mdy(12,31,year)-starty)/365.25);
		if 0<=yrsincare<5 then incaregroup = 0; 
		if 5<=yrsincare<10 then incaregroup = 1; 
		if 10<=yrsincare then incaregroup = 2; 
		output;
	end;
run;

* add in a variable to indicate whether patient had an HIV appointment in each year they are in the study sample;
proc sql; 
	create table tmpincare as
	select a.id, a.year, max(b.incare) as incare
	from sample_nonfatal2 a
	left join (select id, 
					  year(encounterdate) as year, 
					  1 as incare 
		from data.visits_&versiondt where (encountertype in ("Initial","HIV primary care") and apptstatus="Arrived")) b
	on a.id=b.id and a.year=b.year
	group by a.id, a.year; 
quit; 

* Fill in years that did not have an HIV care with a 0;
data sample_nonfatal2; 
    merge sample_nonfatal2 tmpincare; 
    by id year; 
    if incare=. then incare=0; 
run;

* Determine number of person-years by combination of covariates;
proc means data=sample_nonfatal2 sum nway noprint;
	var py;
	class year birthmale black agegroup idu incare incaregroup;
	output out=nonfatalpy (drop=_type_) sum=py; 
run;

** get numerator for rates; 
* find all overdose diagnoses (inpatient and outpatien);
data dx; 
	set outdx_tox (in=a keep=id diagnosisdate od opioid cocaine rename=(diagnosisdate=dxdate od=outdx))
	    hosp_tox (in=b keep=id admitdate od opioid cocaine rename=(admitdate=dxdate od=hospdx)); 
	by id dxdate;
	year=year(dxdate); 
	if outdx=1 or hospdx=1 then dxany=1; 
run;

* For any patient-year with a diagnosis, tally number of substance use diagnoses;
proc sql;
	create table dx2 as 
	select id, year, sum(outdx) as outdx, sum(hospdx) as hospdx, sum(opioid) as opioid, sum(cocaine) as cocaine
	from dx
	group by id, year
	order by id, year; 
quit;

* Now determine age group, and group number of years in care for these diagnoses;
* Also count number of any diagnoses;
data dx3;
	merge dx2 (in=a) data.flat_&versiondt. (in=b); 
	by id; 
	if a and b; 
	age=year-birthyear; 
	if . < age<40 then agegroup = 0;
	if 40<=age<50 then agegroup = 1; 
	if 50<=age<60 then agegroup = 2; 
	if 60<=age    then agegroup = 3; 
	yrsincare = floor((mdy(12,31,year)-starty)/365.25);
	if 0<=yrsincare<5 then incaregroup = 0; 
	if 5<=yrsincare<10 then incaregroup = 1; 
	if 10<=yrsincare then incaregroup = 2; 
	dxany=sum(outdx,hospdx); 
run;

* add the in-care indicator to the events;
data dx3; 
    merge dx3 (in=a) tmpincare; 
    by id year; 
    if a; 
    if incare=. 
    then incare=0; 
run;

* count the number of non-fatal substance use diagnoses by year and other covariates;
proc means data=dx3 sum nway noprint;
	var outdx hospdx dxany opioid cocaine;
	class year birthmale black agegroup idu incare incaregroup;
	output out=nonfatalevent (drop=_type_ _freq_) sum=outdx hospdx dxany opioid cocaine; 
run;

* Join together person-years and number of substance use diagnoses;
* These are counted by year and other covariates;
data nonfatalrates (where=(year>=2016));
	merge nonfatalpy (in=a) nonfatalevent (in=b); 
	by year birthmale black agegroup idu incare incaregroup;  
	lnpy=log(py); 
	if dxany=1 and cocaine=. and opioid=. then noncocopi=1; else noncocopi=0; 
run;

title 'nonfatal diagnosed ODs 2012-2023'; 
proc means data=nonfatalevent sum; var outdx hospdx dxany; run;
proc means data=nonfatalrates n sum; var py dxany outdx hospdx cocaine opioid noncocopi; output out=nonfatalrates_rates sum=py dxany; run;
proc means data=nonfatalrates n sum; var py dxany outdx hospdx cocaine opioid noncocopi; class year; run;
data nonfatalrates_rates (drop=_type_ _freq_); 
	length label print $ 20; 
	order=0; label="total"; value=0; 
	set nonfatalrates_rates; 
	rate=dxany/py*1000; 
	se=sqrt(dxany/(py**2)); 
	lcl=(dxany/py-1.96*se)*1000; 
	ucl=(dxany/py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;
proc freq data=dx; tables dxany*outdx*hospdx / list missing; where year>=2016; run;
proc freq data=dx noprint; tables id / out=tmp; where dxany=1; run;
proc freq data=tmp; tables count; run;

title 'nonfatal diagnosed ODs 2019-2023'; 
proc means data=nonfatalrates n sum noprint; where 2019<=year<=2023; var py dxany; output out=nonfatalrates_19_23 sum=py dxany; run;
data nonfatalrates_19_23 (drop=_type_ _freq_); 
	set nonfatalrates_19_23; 
	rate=dxany/py*1000; 
	se=sqrt(dxany/(py**2)); 
	lcl=(dxany/py-1.96*se)*1000; 
	ucl=(dxany/py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;
proc print data=nonfatalrates_19_23 noobs; run;

* Calculate rates of substance use diagnoses by on covariate at a time;
%ratesby(1,year,nonfatalrates,dxany); 
%ratesby(2,birthmale,nonfatalrates,dxany); 
%ratesby(3,black,nonfatalrates,dxany); 
%ratesby(4,agegroup,nonfatalrates,dxany); 
%ratesby(5,idu,nonfatalrates,dxany); 
%ratesby(6,incare,nonfatalrates,dxany); 
%ratesby(7,incaregroup,nonfatalrates,dxany); 



* ------------------------------------------------------------------------------------------ ;
* descriptive statistics - PROs - table 1; 
* ------------------------------------------------------------------------------------------ ;

* ------------------------------------------------------------------------------------------ ;
* Define macro to calculate summary statistics for each of the covariates of interest;
*  Statistics are weighted by column w;
*   - arguments ;
*     - stat: statistic to calculate (mean, first quartile, etc);
* ------------------------------------------------------------------------------------------ ;
%macro table1tmp (stat); 
proc means data=tmp n nmiss sum mean median q1 q3; 
	var age birthmale black white hisp msm idu aids0 cd4 detvl timesincestarty publicins private 
		fplle300 fpl unstabhouse lastyearincarc adi_us adi_state auddx cuddx ouddx 
		/*alcrev hazalcrev cocrev herrev cursmkrev alcint hazalcint cocint herint cursmkint */
		hazalc coc opi evermoud everbuprenorphine evermethadone buprenorphine methadone naltrexone naloxone
		schizdx bipolardx everdepr recentdepr antidepmed antipsych moodstab benzo opioid_presc everopioid everantipsych; 
	output out=table1 &stat.=age birthmale black white hisp msm idu aids0 cd4 detvl timesincestarty publicins private 
		fplle300 fpl unstabhouse lastyearincarc adi_us adi_state auddx cuddx ouddx 
		/*alcrev hazalcrev cocrev herrev cursmkrev alcint hazalcint cocint herint cursmkint */
		hazalc coc opi evermoud everbuprenorphine evermethadone buprenorphine methadone naltrexone naloxone
		schizdx bipolardx everdepr recentdepr antidepmed antipsych moodstab benzo opioid_presc everopioid everantipsych; 
	weight w;
run;

proc transpose data=table1 (drop=_type_ _freq_) 
    out=table1&stat. (rename=(col1=&stat.));
run;

data table1&stat.; 
    set table1&stat.; 
    row=_n_; 
run;
%mend table1tmp; 

* ------------------------------------------------------------------------------------------ ;
* Define macro to assemble a table one;
*   - arguments ;
*     - data: dataset to build table 1 from;
*     - weight: name of column to weight by;
* ------------------------------------------------------------------------------------------ ;
%macro table1(data,weight);
data tmp; 
    set &data.; 
    one=1; 
    w=&weight.; 
run;

* calculate summary statistics;
%table1tmp(p50);  
%table1tmp(q1);  
%table1tmp(q3);  
%table1tmp(mean);  
%table1tmp(sum);  
%table1tmp(nmiss); 

data table1_&data. (keep=row _name_ col&data.); 
	merge table1p50 table1q1 table1q3 table1mean table1sum table1nmiss;
	by row; 
	length col&data. $ 20; 
	if _name_ in ("age","cd4","timesincestarty","fpl","adi_us","adi_state") then 
		col&data.=strip(put(p50,best5.))||" ("||strip(put(q1,best5.))||", "||strip(put(q3,best5.))||")"; 
	else do; 
		if "&weight."="one" then col&data.=strip(put(sum,best5.))||" ("||strip(put(mean*100,best2.))||")"; 
		else col&data="'("||strip(put(mean*100,best2.))||")"; 
	end;
	output; 
	if _name_ in ("cd4","detvl","private","fpl","adi_state","hazalc","coc","opi") then do;
		_name_="missing"; col&data.=strip(put(nmiss,best5.)); row=row+0.5; output;
	end;
run;

* delete datasets used to construct table 1;
proc datasets nolist; delete table1p50 table1q1 table1q3 table1mean table1sum table1nmiss; quit;
%mend table1; 

* calculate unweighted table 1 statistics;
%table1 (popn_pro,one); 
%table1 (odquestion,one); 

data odquestion; set odquestion; if od=. then od=0; run;
data ods; set odquestion; where od>0; run;
%table1 (ods,one); 

title 'PROs per person'; 
proc freq data=odquestion noprint;
	tables id / out=tmp; 
run;
proc means data=tmp n median q1 q3 min max;
	var count; 
run;
title 'overdoses'; 
proc freq data=odquestion; 
	tables od odnum / missing; 
run;
proc means data=odquestion n sum mean; 
	var od odnum; 
run;
proc means data=odquestion median q1 q3; 
	var odnum; 
	where od>0; 
run;

* weight PRO data to look like sample;
data stacked; 
	set popn_pro (in=a) odquestion (in=b);
	if a then sample=0; 
	if b then sample=1; 
	moud=max(buprenorphine,methadone);
run;


* Fill in missing values of covariates for use in calculating IO selection weights;
%let imputations=40; 
proc mi data=stacked nimpute=&imputations. out=imputed (rename=(_imputation_=k)) seed=9120 noprint;
	class birthmale black msm idu detvl publicins private fplle300 unstabhouse auddx cuddx ouddx hazalc coc opi 
		evermoud buprenorphine methadone naloxone schizdx bipolardx everdepr recentdepr antidepmed antipsych moodstab benzo opioid_presc everopioid;
	fcs; 
	var age birthmale black msm idu cd4 detvl timesincestarty publicins private 
		fplle300 unstabhouse adi_us adi_state auddx cuddx ouddx 
		hazalc coc opi evermoud buprenorphine methadone naloxone
		schizdx bipolardx everdepr recentdepr antidepmed antipsych moodstab benzo opioid_presc everopioid; 
	fcs discrim (birthmale black msm idu detvl publicins private fplle300 unstabhouse auddx cuddx ouddx hazalc coc opi 
		evermoud buprenorphine methadone naloxone schizdx bipolardx everdepr recentdepr antidepmed antipsych moodstab benzo opioid_presc everopioid / classeffects=include); 
run;

*** Inverse odds of sampling weights to make the PROs look like the study sample; 
proc sort data=imputed; by k sample id indexprodt; run;
proc logistic data=imputed desc noprint;
	model sample=age birthmale black msm idu cd4 detvl timesincestarty publicins private 
		fplle300 unstabhouse adi_us adi_state auddx cuddx ouddx 
		hazalc coc opi evermoud buprenorphine methadone naloxone
		schizdx bipolardx everdepr recentdepr antidepmed antipsych moodstab benzo opioid_presc everopioid; 
	output out=pden (keep=k sample id indexprodt pden) p=pden; 
	by k;
run;

proc logistic data=imputed desc noprint;
	model sample=; 
	output out=pnum (keep=k sample id indexprodt pnum) p=pnum; 
	by k;
run;

data imputed2;
	merge imputed pden pnum;
	by k sample id indexprodt; 
	if sample=1 then iow=(pnum/(1-pnum))/(pden/(1-pden)); 
	if sample=0 then delete; 
	cd4100=cd4/100; 
	age5=age/5;
	odnum=assist_2019_77-1; 
	if assist_2019_77=. then odnum=0; 
	if sample=1 and od=. then od=0; 
	py=0.5; 
	year=year(indexprodt); 
	if age<50 then agelt50=1; else agelt50=0; 
	if 60<=age then agege60=1; else agege60=0; 
	psychmed=max(antidepmed,antipsych,moodstab); 
	smhd=max(schizdx,bipolardx); 
	curmoud=max(buprenorphine,methadone); 
	if . < age<40 then agegroup = 0;
	if 40<=age<50 then agegroup = 1; 
	if 50<=age<60 then agegroup = 2; 
	if 60<=age    then agegroup = 3; 
	yrsincare = floor((mdy(12,31,year)-starty)/365.25);
	if 0<=yrsincare<5 then incaregroup = 0; 
	if 5<=yrsincare<10 then incaregroup = 1; 
	if 10<=yrsincare then incaregroup = 2; 
	adi_us10=adi_us/10; 
run;
/*proc means data=imputed2 n nmiss min max mean; var iow; run;*/

* calculate table 1, using inverse odds of sampling weights;
%table1 (imputed2,iow); 
data table1 (drop=row); 
	merge table1_popn_pro table1_imputed2 table1_odquestion table1_ods; 
	by row; 
run;

proc export data=table1 outfile="S:\JHU_HIVcohorts\Analyses_Lesko\overdose description\table1.xlsx" dbms=xlsx replace; run;


title 'nonfatal self-reported overdoses';
proc means data=imputed2 sum; var py odnum; output out=imputed2_total sum=py odnum; where k=1; run;
data imputed2_rates (drop=_type_ _freq_); length label print $ 20; order=0; label="total"; value=0; set imputed2_total; 
	rate=odnum/py*1000; 
	se=sqrt(odnum/(py**2)); 
	lcl=(odnum/py-1.96*se)*1000; 
	ucl=(odnum/py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;

* ------------------------------------------------------------------------------------------ ;
* Define macro to calculated inverse-odds weighted rate of overdoses among non-fatal overdoses;
*   calculated by different grouping variables, which are stacked together;
*   - arguments ;
*     - order: order for the appended dataset;
*     - var: covariate to group by;
*     - outcome: variable to sum along with person-years;
* ------------------------------------------------------------------------------------------ ;
%macro ratesbyweighted(order,var,outcome); 
proc means data=imputed2 n sum nway noprint;
	var py &outcome.;
	class &var.; 
	weight iow;
	where k=1; 
	output out=imputed2_&var. sum=py &outcome.; 
run;

data imputed2_&var. (drop=_type_ _freq_ rename=(&var.=value)); 
    length label print $ 20; order=&order.; label="&var."; 
    set imputed2_&var.; 
    rate=&outcome./py*1000; 
	se=sqrt(&outcome./(py**2)); 
	lcl=(&outcome./py-1.96*se)*1000; 
	ucl=(&outcome./py+1.96*se)*1000; 
	print=strip(put(rate,4.1))||" ("||strip(put(lcl,4.1))||", "||strip(put(ucl,4.1))||")"; 
run;

proc append base=imputed2_rates data=imputed2_&var.; run;
proc datasets nolist; delete imputed2_&var.; quit; 
%mend ratesbyweighted; 

%ratesbyweighted(1,year,odnum); 
%ratesbyweighted(2,birthmale,odnum); 
%ratesbyweighted(3,black,odnum); 
%ratesbyweighted(4,agegroup,odnum); 
%ratesbyweighted(5,idu,odnum); 
%ratesbyweighted(7,incaregroup,odnum); 

data table2;
	merge fatalrates_rates (rename=(py=fatalpy print=fatalrate))
		nonfatalrates_rates (rename=(py=nonfatalpy print=nonfatalrate))
		imputed2_rates (drop=py odnum rename=(print=prorate)); 
	by order value;
run; 
proc export data=table2 outfile="S:\JHU_HIVcohorts\Analyses_Lesko\overdose description\table2.xlsx" dbms=xlsx replace; run;


*calculate odds ratios for reporting a prior OD on a PRO; 
title2 "weighted - crude"; 
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = agegroup / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1; 
	by k; *because of the imputation, everything should be done within each of k imputed datasets and then estimates combined with rubins rules; 
	weight iow; *to make estimates apply to the target population of interest; 
	ods output GEEEmpPEst=ests; 
run;
data ests; 
    set ests; 
	where parm="agegroup";
run;
*combine k estimates with rubins rules; 
proc means data=ests noprint nway; var estimate; class level1; output out=point mean=point; run;
proc means data=ests noprint nway; var stderr; class level1; output out=u mean=u; run;
proc sort data=ests; by level1; run;
proc sort data=point; by level1; run;
data ests; merge ests point; by level1; bk=(estimate-point)**2; run;
proc means data=ests noprint nway; var bk; class level1; output out=bk sum=bk; run;
data weightedor (keep=row varlabel point lcl ucl print); 
	length varlabel $ 15; 
	merge bk u point; 
	by level1;
	row=_n_+1; 
	b=(1/(&imputations.-1))*bk; t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	varlabel="agegroup-"||strip(level1); 
	print=strip(put(round(exp(point),0.01),5.2))||" ("||strip(put(round(exp(lcl),0.01),5.2))||", "||strip(put(round(exp(ucl),0.01),5.2))||")"; 
	run;

*** crude ORs; 
%macro ors(var,row); 
title2 "weighted - crude"; 
proc genmod data=imputed2 desc; 
    class id;
    model od = &var. / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
data ests; set ests; 
	where parm="&var.";
	run;
proc means data=ests noprint; var estimate; output out=point mean=point; run;
proc means data=ests noprint; var stderr; output out=u mean=u; run;
data ests; set ests; if _n_=1 then set point; bk=(estimate-point)**2; run;
proc means data=ests noprint; var bk; output out=bk sum=bk; run;
data tmp (keep=row varlabel point lcl ucl print); set bk; length varlabel $ 15; 
	if _n_=1 then set u; if _n_=1 then set point; 
	row=&row.; 
	b=(1/(&imputations.-1))*bk; t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	varlabel="&var."; 
	print=strip(put(round(exp(point),0.01),5.2))||" ("||strip(put(round(exp(lcl),0.01),5.2))||", "||strip(put(round(exp(ucl),0.01),5.2))||")"; 
	run;
proc append data=tmp base=weightedor; run;
%mend ors; 
%ors(age5,1);
%ors(birthmale,5);
%ors(black,6);
%ors(idu,7);
%ors(msm,8);
%ors(cd4100,9);
%ors(detvl,10);
%ors(timesincestarty,11);
%ors(publicins,12);
%ors(private,12.5);
%ors(fplle300,13);
%ors(unstabhouse,14);
%ors(adi_us10,15); 
%ors(adi_state,16); 
%ors(hazalc,17);
%ors(coc,18);
%ors(opi,19);
%ors(evermoud,20);
%ors(curmoud,21);
%ors(naloxone,22);
%ors(auddx,23);
%ors(cuddx,24);
%ors(ouddx,25);
%ors(schizdx,26);
%ors(bipolardx,27);
%ors(everdepr,28);
%ors(recentdepr,29);
%ors(antidepmed,30);
%ors(antipsych,31);
%ors(moodstab,32);
%ors(opioid_presc,33);
%ors(everopioid,34); 


*** (minimally adjusted) ORs; 
title2 "weighted - adjusted"; 
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = agegroup birthmale idu msm / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1; 
	by k; *because of the imputation, everything should be done within each of k imputed datasets and then estimates combined with rubins rules; 
	weight iow; *to make estimates apply to the target population of interest; 
	ods output GEEEmpPEst=ests; 
run;
data ests; 
    set ests; 
	where parm="agegroup";
run;
*combine k estimates with rubins rules; 
proc means data=ests noprint nway; var estimate; class level1; output out=point mean=point; run;
proc means data=ests noprint nway; var stderr; class level1; output out=u mean=u; run;
proc sort data=ests; by level1; run;
proc sort data=point; by level1; run;
data ests; merge ests point; by level1; bk=(estimate-point)**2; run;
proc means data=ests noprint nway; var bk; class level1; output out=bk sum=bk; run;
data weightedadjor (keep=row varlabel point lcl ucl print); 
	length varlabel $ 15; 
	merge bk u point; 
	by level1;
	row=_n_+1; 
	b=(1/(&imputations.-1))*bk; t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	varlabel="agegroup-"||strip(level1); 
	print=strip(put(round(exp(point),0.01),5.2))||" ("||strip(put(round(exp(lcl),0.01),5.2))||", "||strip(put(round(exp(ucl),0.01),5.2))||")"; 
	run;
%macro adjors(var,row); 
title2 "weighted - adjusted"; 
%if "&var."="birthmale" %then %do;
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = &var. agegroup idu msm / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
%end;
%else %if "&var."="idu" %then %do;
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = &var. agegroup birthmale msm / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
%end;
%else %if "&var."="msm" %then %do;
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = &var. agegroup birthmale idu / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
%end;
%else %do;
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = &var. agegroup birthmale idu msm / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
%end;
data ests; set ests; 
	where parm="&var.";
	run;
proc means data=ests noprint; var estimate; output out=point mean=point; run;
proc means data=ests noprint; var stderr; output out=u mean=u; run;
data ests; set ests; if _n_=1 then set point; bk=(estimate-point)**2; run;
proc means data=ests noprint; var bk; output out=bk sum=bk; run;
data tmp (keep=row varlabel point lcl ucl print); set bk; length varlabel $ 15; 
	if _n_=1 then set u; if _n_=1 then set point; 
	row=&row.; 
	b=(1/(&imputations.-1))*bk; t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	varlabel="&var."; 
	print=strip(put(round(exp(point),0.01),5.2))||" ("||strip(put(round(exp(lcl),0.01),5.2))||", "||strip(put(round(exp(ucl),0.01),5.2))||")"; 
	run;
proc append data=tmp base=weightedadjor; run;
%mend adjors; 
%adjors(age5,1);
%adjors(birthmale,5);
%adjors(black,6);
%adjors(idu,7);
%adjors(msm,8);
%adjors(cd4100,9);
%adjors(detvl,10);
%adjors(timesincestarty,11);
%adjors(publicins,12);
%adjors(private,12.5);
%adjors(fplle300,13);
%adjors(unstabhouse,14);
%adjors(adi_us10,15); 
%adjors(adi_state,16); 
%adjors(hazalc,17);
%adjors(coc,18);
%adjors(opi,19);
%adjors(evermoud,20);
%adjors(curmoud,21);
%adjors(naloxone,22);
%adjors(auddx,23);
%adjors(cuddx,24);
%adjors(ouddx,25);
%adjors(schizdx,26);
%adjors(bipolardx,27);
%adjors(everdepr,28);
%adjors(recentdepr,29);
%adjors(antidepmed,30);
%adjors(antipsych,31);
%adjors(moodstab,32);
%adjors(opioid_presc,33);
%adjors(everopioid,34); 



*** (minimally adjusted) ORs IN PEOPLE WITHOUT PRIOR IDU; 
title2 "weighted - adjusted, PWoID"; 
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = agegroup birthmale msm / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1 and idu=0; 
	by k; *because of the imputation, everything should be done within each of k imputed datasets and then estimates combined with rubins rules; 
	weight iow; *to make estimates apply to the target population of interest; 
	ods output GEEEmpPEst=ests; 
run;
data ests; 
    set ests; 
	where parm="agegroup";
run;
*combine k estimates with rubins rules; 
proc means data=ests noprint nway; var estimate; class level1; output out=point mean=point; run;
proc means data=ests noprint nway; var stderr; class level1; output out=u mean=u; run;
proc sort data=ests; by level1; run;
proc sort data=point; by level1; run;
data ests; merge ests point; by level1; bk=(estimate-point)**2; run;
proc means data=ests noprint nway; var bk; class level1; output out=bk sum=bk; run;
data noIDUadjor (keep=row varlabel point lcl ucl print); 
	length varlabel $ 15; 
	merge bk u point; 
	by level1;
	row=_n_+1; 
	b=(1/(&imputations.-1))*bk; t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	varlabel="agegroup-"||strip(level1); 
	print=strip(put(round(exp(point),0.01),5.2))||" ("||strip(put(round(exp(lcl),0.01),5.2))||", "||strip(put(round(exp(ucl),0.01),5.2))||")"; 
	run;
%macro noIDUors(var,row); 
title2 "weighted - adjusted"; 
%if "&var."="birthmale" %then %do;
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = &var. agegroup msm / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1 and idu=0; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
%end;
%else %if "&var."="msm" %then %do;
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = &var. agegroup birthmale / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1 and idu=0; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
%end;
%else %do;
proc genmod data=imputed2 desc; 
    class id agegroup (ref="0") / param=ref;
    model od = &var. agegroup birthmale msm / dist=bin link=logit;
    repeated subject=id / type=ind;
	where sample=1 and idu=0; 
	by k; 
	weight iow; 
	ods output GEEEmpPEst=ests; 
	run;
%end;
data ests; set ests; 
	where parm="&var.";
	run;
proc means data=ests noprint; var estimate; output out=point mean=point; run;
proc means data=ests noprint; var stderr; output out=u mean=u; run;
data ests; set ests; if _n_=1 then set point; bk=(estimate-point)**2; run;
proc means data=ests noprint; var bk; output out=bk sum=bk; run;
data tmp (keep=row varlabel point lcl ucl print); set bk; length varlabel $ 15; 
	if _n_=1 then set u; if _n_=1 then set point; 
	row=&row.; 
	b=(1/(&imputations.-1))*bk; t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	varlabel="&var."; 
	print=strip(put(round(exp(point),0.01),5.2))||" ("||strip(put(round(exp(lcl),0.01),5.2))||", "||strip(put(round(exp(ucl),0.01),5.2))||")"; 
	run;
proc append data=tmp base=noIDUadjor; run;
%mend noIDUors; 
%noIDUors(age5,1);
%noIDUors(birthmale,5);
%noIDUors(black,6);
%noIDUors(msm,8);
%noIDUors(cd4100,9);
%noIDUors(detvl,10);
%noIDUors(timesincestarty,11);
%noIDUors(publicins,12);
%noIDUors(private,12.5);
%noIDUors(fplle300,13);
%noIDUors(unstabhouse,14);
%noIDUors(adi_us10,15); 
%noIDUors(adi_state,16); 
%noIDUors(hazalc,17);
%noIDUors(coc,18);
%noIDUors(opi,19);
%noIDUors(evermoud,20);
%noIDUors(curmoud,21);
%noIDUors(naloxone,22);
%noIDUors(auddx,23);
%noIDUors(cuddx,24);
%noIDUors(ouddx,25);
%noIDUors(schizdx,26);
%noIDUors(bipolardx,27);
%noIDUors(everdepr,28);
%noIDUors(recentdepr,29);
%noIDUors(antidepmed,30);
%noIDUors(antipsych,31);
%noIDUors(moodstab,32);
%noIDUors(opioid_presc,33);
%noIDUors(everopioid,34); 


proc sort data=weightedor; by row; run;
proc sort data=weightedadjor; by row; run;
proc sort data=noIDUors; by row; run;
data table3 (drop= row);
	merge weightedor (rename=(print=crudeor) drop=point lcl ucl)
		weightedadjor (rename=(print=adjor) drop=point lcl ucl)
		noIDUors (rename=(print=nonIDUor) drop=point lcl ucl);
	by row; 
	run;
proc export data=table3 outfile="S:\JHU_HIVcohorts\Analyses_Lesko\overdose description\table3.xlsx" dbms=xlsx replace; run;

* ------------------------------------------------------------------------------------------ ;
* association between non-fatal and fatal overdose; 
* ------------------------------------------------------------------------------------------ ;
* self-reported non-fatal overdoses;
proc sort data=imputed2 out=imputed3; by id; run;
data imputed3;
	merge imputed3 (in=a where=(indexprodt<'31dec2023'd)) dth (keep=id oddth in=b);
	by id; 
	if a and b; 
	tdth=(min(dod,'31dec2023'd)-indexprodt)/365.25;
	if tdth=(dod-indexprodt)/365.25 and oddth=. then oddth=2;
	else if tdth=(dod-indexprodt)/365.25 and oddth=1 then oddth=1;
	else if oddth=. then oddth=0; 
	run;

*** does non-fatal od lead to fatal od; 
title 'does non-fatal OD lead to fatal OD - unadjusted';
proc means data=imputed3 nmiss min max median q1 q3; var tdth; class oddth; run; 
proc sort data=imputed3; by k; run;
proc phreg data=imputed3 covs (aggregate);
	model tdth*oddth(0,2) = od; 
	estimate 'od' od 1 / cl exp; 
	where sample=1; 
	by k; 
	weight iow; 
	id id; 
	ods output ParameterEstimates=ests; 
	run;
proc means data=ests noprint nway; class parameter; var estimate; output out=point mean=point; run;
proc means data=ests noprint nway; class parameter; var stderr; output out=u mean=u; run;
proc sort data=ests; by parameter; run;
data ests; merge ests point; by parameter; bk=(estimate-point)**2; run;
proc means data=ests noprint nway; class parameter; var bk; output out=bk sum=bk; run;
data print; 
	merge point u bk; 
	by parameter; 
	b=(1/(&imputations.-1))*bk; 
	t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	print=strip(put(exp(point),best5.2))||" ("||strip(put(exp(lcl),best5.2))||", "||strip(put(exp(ucl),best5.2))||")"; 
	run;
proc print data=print noobs; 
	var print;
	run;

*adjusted; 
data imputed3; set imputed3; seriousMH=max(schizdx,bipolardx); 
	if agegroup = 1 then agege40lt50=1; else agege40lt50=0; 
	if agegroup = 2 then agege50lt60=1; else agege50lt60=0; 
	if agegroup = 3 then agege60=1; else agege60=0; 
run;
title 'unadjusted HR for non-fatal OD on fatal OD'; 
proc phreg data=imputed3 covs (aggregate);
	model tdth*oddth(0,2) = agege40lt50 agege50lt60 agege60; 
	where sample=1; 
	by k; 
	weight iow; 
	id id; 
	ods output ParameterEstimates=ests; 
	run;
data ests; set ests; by k; if first.k then row=1; else row+1; run;
%macro hr(var,row); 
proc phreg data=imputed3 covs (aggregate);
	model tdth*oddth(0,2) = &var.;  
	where sample=1; 
	by k; 
	weight iow; 
	id id; 
	ods output ParameterEstimates=ests_tmp; 
	run;
data ests; set ests ests_tmp (in=b); if b then row=&row.; run;
%mend hr; 
%hr(od,4); 
%hr(birthmale,5); 
%hr(black,6); 
%hr(idu,7); 
%hr(msm,8); 
%hr(cd4100,9); 
%hr(detvl,10); 
%hr(timesincestarty,11); 
%hr(fplle300,12); 
%hr(unstabhouse,13); 
%hr(adi_us10,14); 
%hr(hazalc,15); 
%hr(coc,16); 
%hr(opi,17); 
%hr(evermoud,18); 
%hr(curmoud,19); 
%hr(naloxone,20); 
%hr(auddx,21); 
%hr(cuddx,22); 
%hr(ouddx,23); 
%hr(seriousMH,24); 
%hr(everdepr,25); 
%hr(recentdepr,26); 
%hr(antidepmed,27); 
%hr(antipsych,28); 
%hr(moodstab,29); 
%hr(opioid_presc,30); 
proc means data=ests noprint nway; class parameter; var estimate; output out=point mean=point; run;
proc means data=ests noprint nway; class parameter; var stderr; output out=u mean=u; run;
proc sort data=ests; by parameter; run;
data ests; merge ests point; by parameter; bk=(estimate-point)**2; run;
proc means data=ests noprint nway; class parameter; var bk; output out=bk sum=bk; run;
data print_unadj; 
	merge ests (where=(k=1) keep=k parameter row) point u bk; 
	by parameter; 
	b=(1/(&imputations.-1))*bk; 
	t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	unadjusted=strip(put(exp(point),5.2))||" ("||strip(put(exp(lcl),5.2))||", "||strip(put(exp(ucl),5.2))||")"; 
	run;
proc sort data=print_unadj; by row; run;

title 'adjusted HR for non-fatal OD on fatal OD'; 
proc phreg data=imputed3 covs (aggregate);
	model tdth*oddth(0,2) = agege40lt50 agege50lt60 agege60 od birthmale black idu msm cd4100
							detvl timesincestarty fplle300 unstabhouse adi_us10 hazalc coc opi evermoud curmoud
							naloxone auddx cuddx ouddx seriousMH everdepr recentdepr antidepmed antipsych moodstab opioid_presc; 
	where sample=1; 
	by k; 
	weight iow; 
	id id; 
	ods output ParameterEstimates=ests; 
	run;
data ests; set ests; by k; if first.k then row=1; else row+1; run;
proc means data=ests noprint nway; class parameter; var estimate; output out=point mean=point; run;
proc means data=ests noprint nway; class parameter; var stderr; output out=u mean=u; run;
proc sort data=ests; by parameter; run;
data ests; merge ests point; by parameter; bk=(estimate-point)**2; run;
proc means data=ests noprint nway; class parameter; var bk; output out=bk sum=bk; run;
data print_adj; 
	merge ests (where=(k=1) keep=k parameter row) point u bk; 
	by parameter; 
	b=(1/(&imputations.-1))*bk; 
	t=u+(1+1/&imputations.)*b; 
	lcl=point-1.96*t;
	ucl=point+1.96*t;
	adjusted=strip(put(exp(point),5.2))||" ("||strip(put(exp(lcl),5.2))||", "||strip(put(exp(ucl),5.2))||")"; 
	run;
proc sort data=print_adj; by row; run;
data table4; merge print_unadj print_adj; by row; 
	keep row parameter unadjusted adjusted; 
	run; 
proc export data=table4 outfile="S:\JHU_HIVcohorts\Analyses_Lesko\overdose description\table4.xlsx" dbms=xlsx replace; run;



**last check on ODs in people without prior reported/documented substance use; 
title 'prior reported or documented substance use for overdoses'; 
data check; 
	set imputed2; 
	where k=1 and sample=1; 
	if od=1 and coc=0 and opi=0 and cuddx=0 and ouddx=0 then check=1; 
	else check=0; 
	run;
proc freq data=check; tables od*check; run;
proc freq data=check; tables lifetime: recent:; where check=1; run;
proc freq data=imputed2; where k=1 and sample=1 and od=1; tables ouddx*opi*cuddx*coc / list; run;
